import Foundation
import Darwin
import OSLog
import OrganizerCore

/// Individual legacy extras only. No operation here filters their shared owner.
@MainActor
final class SystemUIServerExtras {
    enum Failure: Error, LocalizedError {
        case unavailable, ambiguous(String), operation(String, OSStatus), verification(String)
        var diagnosticCode: String {
            switch self {
            case .unavailable: "legacyExtraUnavailable"
            case .ambiguous: "legacyExtraIdentityAmbiguous"
            case .operation: "legacyExtraOperationFailed"
            case .verification: "legacyExtraVerificationFailed"
            }
        }
        var errorDescription: String? {
            switch self {
            case .unavailable: "Legacy menu extra API or restoration bundle is unavailable."
            case .ambiguous(let id): "Legacy menu extra identity is not unique: \(id)."
            case .operation(let id, let status): "Legacy menu extra operation failed: \(id) (\(status))."
            case .verification(let id): "Legacy menu extra visibility could not be verified: \(id)."
            }
        }
    }

    struct API {
        var handle: (String) throws -> UInt32?
        var add: (URL) -> OSStatus
    }

    struct ReceiptStore {
        var load: () -> Set<String>
        var save: (Set<String>) throws -> Void

        static var standard: ReceiptStore {
            let defaults = UserDefaults.standard
            let key = "LegacyMenuExtrasPendingRestoration"
            return ReceiptStore(load: { Set(defaults.stringArray(forKey: key) ?? []) }, save: { ids in
                defaults.set(ids.sorted(), forKey: key)
                // Persist the recovery intent before mutating SystemUIServer.
                guard defaults.synchronize() else { throw Failure.unavailable }
            })
        }
    }

    private let receiptStore: ReceiptStore
    private let logger = Logger(subsystem: "local.menubarorganizer.app", category: "legacyExtras")
    private let api: API?
    private let bundles: [String: [URL]]
    private let inventory: (Set<String>) async throws -> [DiscoveredItem]
    private let pause: () async throws -> Void
    /// Keep restoration receipts even after a failed remove/add or verification.
    private(set) var removed: Set<String> = []
    var isActive: Bool { !removed.isEmpty }
    /// Transient evidence owned by this backend, never a saved-layout assumption.
    var discoveryRemovedExtraIDs: Set<String> {
        guard let api else { return [] }
        return Set(removed.filter { (try? api.handle($0)) == nil })
    }

    private func readInventory() async throws -> [DiscoveredItem] {
        try await inventory(discoveryRemovedExtraIDs)
    }

    init(api: API? = SystemUIServerExtras.loadAPI(), bundles: [String: [URL]] = SystemUIServerExtras.extraBundles(),
         inventory: @escaping (Set<String>) async throws -> [DiscoveredItem] = { removed in
             try await NativeDiscovery.scanSystemUIServer(removedLegacyExtraIDs: removed).map(\.item)
         },
         pause: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) },
         receiptStore: ReceiptStore = .standard) {
        self.api = api; self.bundles = bundles; self.inventory = inventory; self.pause = pause
        self.receiptStore = receiptStore
        self.removed = receiptStore.load().intersection(ItemRegistry.legacyExtraBundleIDs)
        if !removed.isEmpty {
            logger.notice("Legacy recovery loaded; pending=\(self.removed.sorted().joined(separator: ","), privacy: .public)")
        }
    }

    func restoreAll() async throws {
        try await restore(removed)
    }

    private func restore(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { return }
        guard let api else { throw Failure.unavailable }
        var firstError: (any Error)?
        var candidates: [String] = []
        // Add every restorable extra before waiting for AX. Keep failed receipts
        // and verify successful additions even if another addition failed.
        for id in ids.sorted() {
            do {
                guard let paths = bundles[id], paths.count == 1 else { throw Failure.unavailable }
                if try api.handle(id) == nil {
                    let status = api.add(paths[0])
                    logger.notice("CoreMenuExtra add; id=\(id, privacy: .public); status=\(status, privacy: .public)")
                    guard status == 0 else { throw Failure.operation(id, status) }
                }
                candidates.append(id)
            } catch { if firstError == nil { firstError = error } }
        }
        if !candidates.isEmpty {
            do {
                try await verify(candidates.joined(separator: ","), phase: "restore") { current in
                    try candidates.allSatisfy {
                        guard Self.uniqueVisible($0, in: current) else { return false }
                        return try api.handle($0) != nil
                    }
                }
                let pending = removed.subtracting(candidates)
                try receiptStore.save(pending)
                removed = pending
            } catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    private func verify(_ id: String, phase: String, matches: ([DiscoveredItem]) throws -> Bool) async throws {
        for attempt in 0..<10 {
            if try matches(try await readInventory()) { return }
            if attempt < 9 { try await pause() }
        }
        throw Failure.verification(id)
    }

    private static func key(_ id: String) -> String { "status:com.apple.systemuiserver::\(id)" }
    private static func uniqueVisible(_ id: String, in items: [DiscoveredItem]) -> Bool {
        let matches = items.filter { $0.bundleID == "com.apple.systemuiserver" && $0.positionTableKey == key(id) }
        return matches.count == 1 && matches[0].isSupported && matches[0].isDirectlyAccessible
    }

    private static func extraBundles() -> [String: [URL]] {
        let directory = URL(fileURLWithPath: "/System/Library/CoreServices/Menu Extras", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: [String: [URL]] = [:]
        for url in urls where url.pathExtension == "menu" {
            guard let id = Bundle(url: url)?.bundleIdentifier, ItemRegistry.legacyExtraBundleIDs.contains(id) else { continue }
            result[id, default: []].append(url)
        }
        return result
    }

    /// ABI follows happy666End/MenuBarHider's SystemUIServerExtras.swift.
    /// Keep the framework open for the entire lifetime of the function pointers.
    private static func loadAPI() -> API? {
        typealias Handle = UnsafeMutableRawPointer
        typealias Get = @convention(c) (CFString, UnsafeMutablePointer<Handle?>) -> OSStatus
        typealias Add = @convention(c) (CFURL, Int32, Int32, Int32, Int32, Int32) -> OSStatus
        guard let image = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW | RTLD_LOCAL) else { return nil }
        guard let getSymbol = dlsym(image, "CoreMenuExtraGetMenuExtra"),
              let addSymbol = dlsym(image, "CoreMenuExtraAddMenuExtra") else { dlclose(image); return nil }
        let get = unsafeBitCast(getSymbol, to: Get.self)
        let add = unsafeBitCast(addSymbol, to: Add.self)
        return API(handle: { id in
            var raw: Handle?
            let status = get(id as CFString, &raw)
            Logger(subsystem: "local.menubarorganizer.app", category: "legacyExtras")
                .info("CoreMenuExtra get; id=\(id, privacy: .public); status=\(status, privacy: .public); handlePresent=\(raw != nil, privacy: .public)")
            // Like the reference, an unsuccessful get yields no loaded handle.
            // This never proves absence: AX must independently verify removal,
            // and a preflight without a loaded handle never authorizes hiding.
            guard status == 0 else { return nil }
            // The private API writes only the low 32 bits of this out pointer.
            let value = UInt32(truncatingIfNeeded: UInt(bitPattern: raw))
            return value == 0 ? nil : value
        },
        add: { url in add(url as CFURL, 0, 0, 0, 0, 0) })
    }
}
