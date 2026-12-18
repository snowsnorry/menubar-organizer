import AppKit
import Darwin
import OrganizerCore

@MainActor
final class RecoverySession {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MenubarOrganizer")
    }

    private let directory: URL
    private var file: URL { directory.appendingPathComponent("recovery.json") }
    private var lockFD: Int32 = -1
    private var helper: Process?
    private var channel: Pipe?
    private(set) var journal = RecoveryJournal()
    private(set) var protectedDomains = Set<Domain>()
    var ready: Bool { lockFD >= 0 && helper?.isRunning == true && !protectedDomains.isEmpty }
    var onLoss: (() -> Void)?

    init(directory: URL = RecoverySession.directory) { self.directory = directory }

    func acquire() throws {
        guard lockFD < 0 else { return }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        let attrs = try manager.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw PreferenceError.unavailable }
        try manager.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        let fd = open(directory.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PreferenceError.locked }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw PreferenceError.locked }
        lockFD = fd
        do {
            if manager.fileExists(atPath:file.path) {
                let info = try manager.attributesOfItem(atPath:file.path)
                guard info[.type] as? FileAttributeType == .typeRegular else { throw PreferenceError.incompatible }
                let loaded = try JSONDecoder().decode(RecoveryJournal.self,from:Data(contentsOf:file))
                guard loaded.version == 1 else { throw PreferenceError.incompatible }
                journal = loaded
            }
        } catch { release(); throw error }
    }

    func release() {
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        stopHelper()
    }

    private func persist(_ next: RecoveryJournal) throws {
        guard lockFD >= 0 else { throw PreferenceError.locked }
        if next.records.isEmpty && next.external.isEmpty {
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        } else {
            let temporary = directory.appendingPathComponent(".recovery-\(UUID().uuidString)")
            let bytes = try JSONEncoder().encode(next)
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes:[.posixPermissions:0o600])
            else { throw PreferenceError.unavailable }
            defer { try? FileManager.default.removeItem(at:temporary) }
            let handle = try FileHandle(forWritingTo:temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf:bytes)
            try handle.synchronize()
            guard rename(temporary.path,file.path) == 0 else { throw PreferenceError.unavailable }
        }
        journal = next
    }

    func capture(_ current: Preferences, external: Set<String> = []) throws {
        var next = journal
        next.reconcile(current)
        for key in external where !key.hasPrefix("position:") { next.external[key] = current[key] }
        if next != journal { try persist(next) }
    }

    func saved(_ keys: Set<String>) throws {
        var next = journal
        for key in keys { next.external[key] = nil }
        if next != journal { try persist(next) }
    }

    func apply(_ changes: Preferences, matching before: Preferences, preferences: SystemPreferences) async throws -> Preferences {
        var confirmed = Preferences()
        for domain in Domain.allCases {
            let patch = changes.filter { Domain.of($0.key) == domain }
            if patch.isEmpty { continue }
            guard ready, protectedDomains.contains(domain) else { throw PreferenceError.protection }
            let fresh = try preferences.read(domain)
            guard patch.keys.allSatisfy({ before[$0] == fresh[$0] }) else { throw PreferenceError.stale }
            var next = journal
            try next.prepare(patch,current:fresh)
            try persist(next)
            guard ready else { throw PreferenceError.protection }
            try await preferences.write(patch,domain:domain,matching:fresh)
            let current = try await verify(patch,domain:domain,preferences:preferences)
            try capture(current.filter { patch[$0.key] != nil })
            confirmed.merge(patch) { _, value in value }
        }
        return confirmed
    }

    private func verify(_ patch: Preferences, domain: Domain, preferences: SystemPreferences) async throws -> Preferences {
        for attempt in 0..<12 {
            if attempt > 0 { try await Task.sleep(for:.milliseconds(120)) }
            guard let current = try? preferences.read(domain),
                  patch.allSatisfy({ current[$0.key] == $0.value }) else { continue }
            if domain == .vpn || domain == .timeMachine {
                let filename = domain == .vpn ? "VPN.menu" : "TimeMachine.menu"
                guard let list = UserDefaults(suiteName:"com.apple.systemuiserver")?.stringArray(forKey:"menuExtras"),
                      case .flag(let shown) = patch.values.first,
                      list.contains(where: { URL(fileURLWithPath:$0).lastPathComponent == filename }) == shown else { continue }
            }
            return current
        }
        throw PreferenceError.verification
    }

    /// The caller holds the session lock, including when recovering a dead owner's session.
    func restore(_ preferences: SystemPreferences) async throws {
        guard lockFD >= 0 else { throw PreferenceError.locked }
        for domain in Domain.allCases {
            guard journal.records.keys.contains(where: { Domain.of($0) == domain }) else { continue }
            do {
                // A crash can close our pipe while a graceful quit or launch
                // is still in flight. Wait before discarding a pending record.
                if domain == .weather, let record = journal.records["Weather"],
                   let previous = record.previous, previous != record.expected {
                    for _ in 0..<12 {
                        guard try preferences.read(domain)["Weather"] == previous else { break }
                        try await Task.sleep(for: .milliseconds(120))
                    }
                }
                let fresh = try preferences.read(domain)
                try capture(fresh)
                let patch = journal.restoration(fresh)
                if patch.isEmpty { continue }
                // Restoring is also a write. Mark its destination before the effect
                // so a successful rollback or a crash cannot look like a manual edit.
                var restoring = journal
                try restoring.prepare(patch,current:fresh)
                try persist(restoring)
                try await preferences.write(patch,domain:domain,matching:fresh)
                let current = try await verify(patch,domain:domain,preferences:preferences)
                try capture(current)
            } catch { continue } // Keep unresolved records. Other domains can still be recovered.
        }
        guard journal.records.isEmpty else { throw PreferenceError.verification }
    }

    private func stopHelper() {
        helper?.terminationHandler = nil
        helper = nil
        protectedDomains.removeAll()
        try? channel?.fileHandleForWriting.close()
        channel = nil
    }

    /// The child is our exact executable. Two inherited private pipes bind the handshake
    /// and lifetime to this particular launch, without a public IPC endpoint.
    func protect() async throws {
        guard lockFD >= 0, let executable = Bundle.main.executableURL else { throw PreferenceError.locked }
        let previous = helper
        let previousChannel = channel
        let child = Process(), lifetime = Pipe(), reply = Pipe()
        let token = UUID().uuidString
        child.executableURL = executable
        child.arguments = ["--recovery-helper",String(getpid()),token]
        child.standardInput = lifetime
        child.standardOutput = reply
        child.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, self.helper === process else { return }
                self.protectedDomains.removeAll()
                self.onLoss?()
            }
        }
        try child.run()
        let handle = reply.fileHandleForReading
        let response = await Task.detached {
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor,1,5000) > 0 else { return "" }
            return String(decoding:handle.availableData,as:UTF8.self)
        }.value.split(separator:" ").map(String.init)
        let domains = Set(response.dropFirst().compactMap(Domain.init(rawValue:)))
        guard child.isRunning, response.first == token, !domains.isEmpty,
              journal.records.keys.allSatisfy({ domains.contains(Domain.of($0)) }) else {
            try? lifetime.fileHandleForWriting.close()
            throw PreferenceError.protection
        }
        // Keep the old guard alive through a permission refresh until its
        // replacement has proved access to all outstanding operations.
        helper = child
        channel = lifetime
        protectedDomains = domains
        previous?.terminationHandler = nil
        try? previousChannel?.fileHandleForWriting.close()
    }

    static func runHelper() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let parent = pid_t(args[2]), parent == getppid(), parent > 1,
              UUID(uuidString:args[3]) != nil else { throw PreferenceError.protection }
        let session = RecoverySession()
        let preferences = SystemPreferences()
        let domains = Domain.allCases.filter { (try? preferences.read($0).isEmpty) == false }
        let response = ([args[3]] + domains.map(\.rawValue)).joined(separator:" ")
        try FileHandle.standardOutput.write(contentsOf:Data(response.utf8))
        await Task.detached { _ = try? FileHandle.standardInput.readToEnd() }.value
        // A live owner can also close the channel while refreshing permissions.
        // In that case the owner's exclusive lock forbids restoration.
        for _ in 0..<10 {
            do { try session.acquire(); break }
            catch PreferenceError.locked {
                if getppid() == parent { return }
                try await Task.sleep(for:.milliseconds(100))
            }
        }
        defer { session.release() }
        try await session.restore(preferences)
    }
}
