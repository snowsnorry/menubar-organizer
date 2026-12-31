import AppKit
import OrganizerCore

final class PreferenceObserver: NSObject {
    private var pairs = [(UserDefaults,String)]()
    private let changed: @Sendable () -> Void
    init(changed: @escaping @Sendable () -> Void) { self.changed = changed }
    func watch(_ name: String,_ keys: [String]) {
        guard let defaults = UserDefaults(suiteName:name) else { return }
        for key in keys {
            defaults.addObserver(self,forKeyPath:key,options:[],context:nil)
            pairs.append((defaults,key))
        }
    }
    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey:Any]?, context: UnsafeMutableRawPointer?) { changed() }
    deinit { for (defaults,key) in pairs { defaults.removeObserver(self,forKeyPath:key) } }
}

@MainActor
final class NativeBackend {
    let preferences = SystemPreferences()
    let recovery = RecoverySession()
    var coordinator = LayoutCoordinator()
    private(set) var inventory = [NativeItem]()
    private var observer: PreferenceObserver?
    private var lastOrder = [String]()
    private var pendingControlMove = false
    private static let controlKeys = [
        "status:\(ItemRegistry.organizerBundleID)::MenubarOrganizerControl",
        "status:MenubarOrganizer::MenubarOrganizerControl"
    ]
    private(set) var current = Preferences()
    var paused = false
    var stopped = false
    var canWrite: Bool { recovery.ready && !paused && !stopped && !competingManager && AXIsProcessTrusted() }
    var competingManager: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let identity = ((app.bundleIdentifier ?? "") + " " + (app.localizedName ?? "")).lowercased()
            return ["bartender","jordanbaird.ice","hiddenbar","minimalbar","dozer","vanilla","menubarhider","ibar"]
                .contains(where:identity.contains)
        }
    }

    func start() async throws {
        try recovery.acquire()
        let old = SystemUIServerExtras()
        if old.isActive && !recovery.journal.records.isEmpty { throw PreferenceError.incompatible }
        await preferences.prepareExtras()
        try await recovery.restore(preferences)
        if old.isActive { try await old.restoreAll() }
    }

    func observe(_ change: @escaping @Sendable () -> Void) {
        let o = PreferenceObserver(changed:change)
        o.watch("com.apple.controlcenter",MenuPolicy.modules)
        o.watch("com.apple.TextInputMenu",["visible"])
        o.watch("com.apple.systemuiserver",["menuExtras"])
        o.watch("com.apple.Siri",["StatusMenuVisible"])
        if recovery.protectedDomains.contains(.apps) { o.watch(preferences.applications.domain,["trackedApplications"]) }
        if recovery.protectedDomains.contains(.positions) { o.watch(preferences.positions.domain,["TrailingItemPreferredPositions"]) }
        observer = o
    }

    private var lastFullScan = Date.distantPast
    private var applicationPresence = ApplicationPresence()
    func invalidateInventory() { lastFullScan = .distantPast }

    private func scan() async throws -> [NativeItem] {
        if !inventory.isEmpty, Date().timeIntervalSince(lastFullScan) < 60 {
            let owners = Set(inventory.compactMap(\.item.bundleID))
                .union(["com.apple.controlcenter","com.apple.MenuBarAgent","com.apple.systemuiserver","com.apple.TextInputMenuAgent"])
            return try await InventoryRecoveryPolicy.read { try await NativeDiscovery.scan(owners:owners) }
        }
        let result = try await InventoryRecoveryPolicy.read { try await NativeDiscovery.scan() }
        lastFullScan = Date()
        return result
    }

    /// The registry, not the current AX inventory, supplies offline owners.
    func catalog(_ saved: LayoutDocument, observations: [NativeItem],
                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> LayoutDocument {
        var doc = saved
        let observationsOnly = observations.map(\.item)
        let oldIDs = Set(doc.entries.map(\.id))
        let registry = current.keys.contains(where: { $0.hasPrefix("app:") }) ? preferences.registry : nil
        var owners = registry?.owners ?? [:]
        for native in observations {
            guard let bundle = native.item.bundleID, !bundle.hasPrefix("com.apple."),
                  let executable = NSRunningApplication(processIdentifier:native.pid)?.executableURL,
                  let owner = registry?.executables[executable.absoluteString], owners[bundle] == nil else { continue }
            owners[bundle] = owner
        }
        // Replace offline placeholders at their saved index once the real status IDs arrive.
        for item in observationsOnly {
            guard let bundle = item.bundleID, let owner = owners[bundle], let id = ItemRegistry.observationID(item),
                  !doc.entries.contains(where:{ $0.id == id }),
                  let index = doc.entries.firstIndex(where:{ $0.id == "offline:"+owner }) else { continue }
            doc.entries[index].id = id
            doc.entries[index].bundleID = bundle
            doc.entries[index].ownerID = owner
            doc.entries[index].name = item.name
        }
        doc = try ItemRegistry.reconcile(observationsOnly,with:doc).layout
        var policies = [String:ItemGroup]()
        for item in saved.entries {
            if let owner = owners[item.bundleID], policies[owner] == nil { policies[owner] = item.group }
        }
        for i in doc.entries.indices {
            let item = doc.entries[i]
            if let owner = owners[item.bundleID] {
                doc.entries[i].ownerID = owner
                if let group = policies[owner] { doc.entries[i].group = group }
                policies[owner] = doc.entries[i].group
            }
            if !oldIDs.contains(item.id), let key = doc.entries[i].policyKey,
               !saved.entries.contains(where: { $0.policyKey == key }) {
                doc.entries[i].pendingImport = true
            }
        }
        for (id,def) in MenuPolicy.system.sorted(by: { $0.key < $1.key })
            where current[def.key] != nil && !doc.entries.contains(where: { $0.id == id }) {
            let names = ["WiFi":"wifi","Bluetooth":"bluetooth","Battery":"battery","UserSwitcher":"userSwitcher",
                         "FocusModes":"focus","Display":"displays","Sound":"sound","ScreenMirroring":"screenMirroring",
                         "AirDrop":"airDrop","KeyboardBrightness":"keyboardBrightness","Input":"inputSource",
                         "VPN":"vpn","TimeMachine":"timeMachine","Siri":"siri"]
            var entry = LayoutEntry(id:id,bundleID:def.bundle,name:L10n.text("system."+(names[def.key] ?? "other")))
            entry.pendingImport = true
            doc.entries.append(entry)
        }
        for key in current.keys.sorted() where key.hasPrefix("app:") && !doc.entries.contains(where: { $0.policyKey == key }) {
            let owner = String(key.dropFirst(4))
            guard let url = ApplicationPresence.installedURL(for: owner) else { continue }
            var item = LayoutEntry(id:"offline:"+owner,bundleID:owner,name:url.deletingPathExtension().lastPathComponent)
            item.pendingImport = true
            doc.entries.append(item)
        }
        // A failed Launch Services lookup across the system is not an uninstall.
        if ApplicationPresence.installedURL(for: "com.apple.finder") != nil {
            let active = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                .union(observationsOnly.compactMap(\.bundleID))
            applicationPresence.removeUninstalled(from: &doc, active: active, now: now,
                installed: { ApplicationPresence.installedURL(for: $0) != nil })
        }
        return try doc.validated()
    }

    func isManaged(_ item: LayoutEntry) -> Bool {
        guard let key = item.policyKey, let raw = current[key], MenuPolicy.mode(key,raw) != nil,
              recovery.protectedDomains.contains(Domain.of(key)), item.pendingImport != true else { return false }
        if key.hasPrefix("app:") {
            let owner = String(key.dropFirst(4))
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier:owner) != nil ||
                    !NSRunningApplication.runningApplications(withBundleIdentifier:owner).isEmpty else { return false }
            if owner != item.bundleID && preferences.registry?.owners[item.bundleID] != owner {
                return inventory.contains { native in
                    guard native.item.bundleID == item.bundleID,
                          let path = NSRunningApplication(processIdentifier:native.pid)?.executableURL?.absoluteString
                    else { return false }
                    return preferences.registry?.executables[path] == owner
                }
            }
        }
        return true
    }

    func rows(_ layout: LayoutDocument) throws -> [RegistryItem] {
        var result = try ItemRegistry.reconcile(inventory.map(\.item),with:layout).items
        let positions = recovery.protectedDomains.contains(.positions) ? keys(inventory, values: current) : [:]
        for i in result.indices {
            let item = result[i].entry
            if item.bundleID == ItemRegistry.organizerBundleID {
                // The control is orderable even though it has no visibility switch.
                result[i].registered = nil
            } else if let key = ItemRegistry.positionOnlyKey(for: item) {
                result[i].registered = false
                result[i].hasVerifiedPosition = positions[item.id] == "position:" + key
            } else if !result[i].isPinnedSystemItem {
                result[i].registered = isManaged(item)
            }
        }
        return result
    }

    func synchronize(_ saved: LayoutDocument, discover: Bool, adopt: Bool) async throws
        -> (layout: LayoutDocument, external: Bool, scanned: Bool) {
        var scanned = discover && AXIsProcessTrusted()
        if scanned { inventory = try await scan() }
        current = preferences.snapshot()
        var layout = try catalog(saved,observations:inventory)
        let changed = coordinator.observe(current,layout:&layout,external:recovery.journal.external)
        let managedKeys = Set(layout.entries.compactMap(\.policyKey))
        try recovery.capture(current,external:changed.intersection(managedKeys))
        let orderChanged = changed.contains { $0.hasPrefix("position:") }
        // A click can beat the debounced KVO refresh. Read the actual order
        // before toggling, even when the caller normally reuses cached AX data.
        if Self.controlKeys.contains(where: { changed.contains("position:" + $0) }) {
            pendingControlMove = true
        }
        if pendingControlMove && !discover && AXIsProcessTrusted() {
            inventory = try await scan()
            scanned = true
        }
        var actual = visibleIDs(inventory,layout:layout)
        let common = Set(lastOrder).intersection(actual)
        let moved = !common.isEmpty && lastOrder.filter(common.contains) != actual.filter(common.contains)
        if (pendingControlMove || (adopt && (orderChanged || moved))) && AXIsProcessTrusted() {
            try await Task.sleep(for:.milliseconds(420))
            let second = try await scan()
            scanned = true
            let verified = visibleIDs(second,layout:layout)
            let controlID = layout.entries.first { $0.bundleID == ItemRegistry.organizerBundleID }?.id
            let hasControl = controlID.map(verified.contains) == true
            if actual == verified && (!pendingControlMove || hasControl) &&
                orderAgreesWithTable(second,ids:verified,values:current) {
                layout = try LayoutEditor.adoptObservedOrder(verified, in: layout)
                inventory = second
                actual = verified
                pendingControlMove = false
            }
        }
        let appeared = Set(actual).subtracting(lastOrder)
        let needsPlacement = adopt && !lastOrder.isEmpty && !moved &&
            layout.entries.contains {
                appeared.contains($0.id) && ($0.policyKey != nil || ItemRegistry.positionOnlyKey(for: $0) != nil)
            }
        if !actual.isEmpty { lastOrder = actual }
        // A moved app can launch while its flag is already off. Its visible
        // icon is deliberately excluded from visibleIDs, so check it separately.
        let needsBinding = scanned && !movedAppBindings(layout).isEmpty
        return (layout,needsBinding || needsPlacement || changed.contains { !$0.hasPrefix("position:") },scanned)
    }

    private func visibleIDs(_ scan: [NativeItem], layout: LayoutDocument) -> [String] {
        let candidates = Set(MenuPolicy.order(layout))
        let eligible = scan.filter { native in
            guard native.item.isDirectlyAccessible, let id = ItemRegistry.observationID(native.item),
                  candidates.contains(id), let item = layout.entries.first(where: { $0.id == id }) else { return false }
            if item.bundleID == ItemRegistry.organizerBundleID { return true }
            if let key = ItemRegistry.positionOnlyKey(for: item) {
                return native.item.bundleID == item.bundleID && native.item.positionTableKey == key &&
                    native.item.isSupported && current["position:" + key] != nil
            }
            guard isManaged(item), let key = item.policyKey, let value = current[key] else { return false }
            return MenuPolicy.mode(key,value) != .off
        }
        guard let first = eligible.first, let display = first.displays.first(where: {
            $0.bounds.contains(CGPoint(x:first.frame.midX,y:first.frame.midY))
        }) else { return [] }
        var ids = [String]()
        var edge = -CGFloat.infinity
        for item in eligible {
            // Adjacent AX hit frames on macOS 27.3 overlap by up to 2 points.
            guard abs(first.frame.midY-item.frame.midY) <= 1, item.frame.minX >= edge-3,
                  display.bounds.contains(CGPoint(x:item.frame.midX,y:item.frame.midY)),
                  let id = ItemRegistry.observationID(item.item), !ids.contains(id) else { return [] }
            ids.append(id)
            edge = item.frame.maxX
        }
        return ids
    }

    private func keys(_ scan: [NativeItem], values: Preferences) -> [String:String] {
        let table = Set(values.keys.filter { $0.hasPrefix("position:") }.map { String($0.dropFirst(9)) })
        let items = scan.map(\.item)
        var mapping = [String:String]()
        for item in items where item.isDirectlyAccessible {
            guard let id = ItemRegistry.observationID(item) else { continue }
            var key = item.positionTableKey
            if item.bundleID == ItemRegistry.organizerBundleID {
                key = Self.controlKeys.first(where: table.contains)
                guard key != nil else { continue }
            }
            if key == nil { key = try? PositionTableKeyResolver.resolve(item:item,inventory:items,tableKeys:table) }
            if let key, table.contains(key) { mapping[id] = "position:"+key }
        }
        return mapping.filter { pair in mapping.values.filter { $0 == pair.value }.count == 1 }
    }

    private func orderAgreesWithTable(_ scan: [NativeItem],ids: [String],values: Preferences) -> Bool {
        let mapping = keys(scan,values:values)
        let numbers = ids.compactMap { id -> Double? in
            guard let key = mapping[id], case .weight(let n) = values[key] else { return nil }
            return n
        }
        return numbers.count >= 2 && numbers == numbers.sorted(by:>) && Set(numbers).count == numbers.count
    }

    private func movedAppBindings(_ layout: LayoutDocument) -> Preferences {
        guard let registry = preferences.registry else { return [:] }
        var result = Preferences()
        for entry in layout.entries {
            let id = entry.bundleID
            let key = "app:" + id
            // The orphaned icon can be stuck either visible or hidden. An AX
            // hit is not required, but the live owner and its item must agree.
            guard entry.policyKey == key,
                  case .appBinding(_, false) = current["appBinding:"+id],
                  let native = inventory.first(where: { $0.item.bundleID == id && $0.item.isSupported }),
                  isManaged(entry) else { continue }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            guard running.count == 1, let app = running.first, !app.isTerminated,
                  app.processIdentifier == native.pid, app.launchDate == native.launchDate,
                  let executable = app.executableURL,
                  let binding = registry.bindingForMovedApp(owner: id, executable: executable) else { continue }
            result["appBinding:"+id] = binding
        }
        return result
    }

    func apply(_ layout: LayoutDocument, order: Bool) async throws -> [String] {
        guard canWrite else { throw PreferenceError.protection }
        var filtered = layout
        let items = try rows(layout)
        let ambiguous = Set(items.filter { $0.availability == .ambiguous }.compactMap(\.entry.policyKey))
        filtered.entries = items.filter { $0.canSetVisibility && !ambiguous.contains($0.entry.policyKey ?? "") }.map(\.entry)
        var changes = coordinator.changes(for:filtered,current:current)
        changes.merge(movedAppBindings(filtered)) { _, binding in binding }
        var failed = [String]()
        for domain in Domain.allCases {
            let part = changes.filter { Domain.of($0.key) == domain }
            guard !part.isEmpty else { continue }
            guard canWrite else { throw PreferenceError.protection }
            do {
                let confirmed = try await recovery.apply(part,matching:current,preferences:preferences)
                current.merge(confirmed) { _, value in value }
                coordinator.acknowledge(confirmed)
            } catch {
                failed += part.keys.sorted()
                // If verification timed out, do not misclassify a late own acknowledgement.
                if let fresh = try? preferences.read(domain) {
                    let ours = part.filter { fresh[$0.key] == $0.value && recovery.journal.records[$0.key]?.expected == $0.value }
                    coordinator.acknowledge(ours)
                    current.merge(ours) { _, value in value }
                }
            }
        }
        if order && !pendingControlMove && recovery.protectedDomains.contains(.positions) && canWrite {
            do { try await align(layout) }
            catch { failed.append(L10n.text("settings.order")) }
        }
        return failed
    }

    private func align(_ layout: LayoutDocument) async throws {
        guard let control = layout.entries.first(where: { $0.bundleID == ItemRegistry.organizerBundleID }) else {
            throw PreferenceError.unavailable
        }
        var previous = [String]()
        var attempts = 0
        for _ in 0..<5 {
            try await Task.sleep(for:.milliseconds(previous.isEmpty ? 180 : 420))
            guard canWrite else { throw PreferenceError.protection }
            let scan = try await self.scan()
            let actual = visibleIDs(scan,layout:layout)
            guard !actual.isEmpty, actual == previous else { previous = actual; continue }
            inventory = scan
            lastOrder = actual
            let mapping = keys(scan,values:current)
            let known = actual.filter { mapping[$0] != nil }
            guard known.contains(control.id) else { throw PreferenceError.unavailable }
            let desired = MenuPolicy.order(layout).filter(known.contains)
            if known == desired {
                if known.count != actual.count { throw PreferenceError.unavailable }
                return
            }
            guard attempts < 2, canWrite else { throw PreferenceError.verification }
            let fresh = try preferences.read(.positions)
            guard fresh == current.filter({ Domain.of($0.key) == .positions }) else { throw PreferenceError.stale }
            let sorted = known.compactMap { id -> Double? in
                guard let key = mapping[id], case .weight(let n) = fresh[key] else { return nil }
                return n
            }.sorted(by:>)
            guard Set(sorted).count == desired.count else { throw PreferenceError.stale }
            var patch = Preferences()
            for (id,number) in zip(desired,sorted) {
                if let key = mapping[id], fresh[key] != .weight(number) { patch[key] = .weight(number) }
            }
            guard !patch.isEmpty else { throw PreferenceError.verification }
            let confirmed = try await recovery.apply(patch,matching:fresh,preferences:preferences)
            coordinator.acknowledge(confirmed)
            current.merge(confirmed) { _, value in value }
            attempts += 1
            previous = []
        }
        throw PreferenceError.verification
    }

    func shutdown() async throws {
        observer = nil
        defer {
            recovery.release()
            preferences.applications.closeAccess()
            preferences.positions.closeAccess()
        }
        try await recovery.restore(preferences)
    }
}
