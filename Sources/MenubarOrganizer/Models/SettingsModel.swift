import AppKit
@preconcurrency import ApplicationServices
import Observation
import OrganizerCore
import ServiceManagement

@MainActor @Observable
final class SettingsModel {
    private(set) var items: [RegistryItem] = []
    private(set) var isBusy = false
    private(set) var accessibilityGranted = false
    private(set) var failureMessage: String?
    private(set) var statusMessage: String?
    private(set) var needsApplications = false
    private(set) var needsPositions = false
    private(set) var collapsed = true
    private var draft = LayoutDraft()
    var hasChanges: Bool { draft.hasChanges }
    var hideDelay: Double { draft.value.hideDelay }
    var launchAtLogin: Bool { draft.value.launchAtLogin }
    var displayedItems: [RegistryItem] { ItemRegistry.settingsRows(items) }
    let isPreview: Bool
    @ObservationIgnored var onFailure: (() -> Void)?
    @ObservationIgnored var onDismissSettings: (() -> Void)?
    @ObservationIgnored var onApplyingSettings: ((Bool) -> Void)?
    @ObservationIgnored private var icons = [String:NSImage]()
    @ObservationIgnored private lazy var store = LayoutStore(url:RecoverySession.directory.appendingPathComponent("layout.json"))
    @ObservationIgnored private lazy var backend = NativeBackend()
    @ObservationIgnored private var reveal = RevealController()
    @ObservationIgnored private var timer: Task<Void,Never>?
    @ObservationIgnored private var polling: Task<Void,Never>?
    @ObservationIgnored private var pending: Task<Void,Never>?
    @ObservationIgnored private var weatherRefresh: Task<Void,Never>?
    @ObservationIgnored private var tail: Task<Void,Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ordering = false
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var pendingApply = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(preview: Bool = CommandLine.arguments.contains("--preview")) { isPreview = preview }

    private func serialized(_ block: @escaping @MainActor () async throws -> Void) async {
        let prior = tail
        let next = Task { @MainActor [weak self] in
            await prior?.value
            guard let self, !self.stopped else { return }
            do { try await block() }
            catch {
                let key = OperationFailureMessage.key(for: String(describing:error)) ?? "status.saveFailed"
                self.failureMessage = L10n.text(key)
            }
        }
        tail = next
        await next.value
    }

    func start() async {
        guard !started else { return }
        started = true
        if isPreview {
            accessibilityGranted = true
            var sound = LayoutEntry(id:"system-position:module:Sound",bundleID:"com.apple.MenuBarAgent",name:L10n.text("system.sound"),group:.hidden)
            sound.showWhenActive = true
            let entries = [LayoutEntry(id:"app:mail",bundleID:"org.mail",name:"Mail"),
                           LayoutEntry(id:"control",bundleID:ItemRegistry.organizerBundleID,name:"Menubar Organizer"),
                           LayoutEntry(id:"app:chat",bundleID:"com.openai.codex",name:"ChatGPT",group:.hidden), sound,
                           LayoutEntry(id:"app:zoom",bundleID:"us.zoom.xos",name:"Zoom",group:.alwaysHidden)]
            draft.accept(LayoutDocument(entries:entries))
            items = (try? ItemRegistry.reconcile([],with:draft.value).items) ?? []
            for i in items.indices { items[i].registered = true }
            statusMessage = L10n.text("status.preview")
            loaded = true
            return
        }
        await serialized { [self] in try await initialize() }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
                await self?.refresh()
            }
        }
    }

    private func initialize() async throws {
        accessibilityGranted = AXIsProcessTrusted()
        do {
            try await backend.start()
            let loadedFile = try store.load()
            if case .recoveredCorruption = loadedFile.status {
                failureMessage = L10n.text("status.loadFailed")
                return
            }
            ordering = loadedFile.status != .missing
            var layout = loadedFile.document
            layout.launchAtLogin = SMAppService.mainApp.status == .enabled
            draft.accept(layout)
            reveal = RevealController(delay:layout.hideDelay)
            if case .migrated = loadedFile.status { statusMessage = L10n.text("status.migrated") }
            backend.recovery.onLoss = { [weak self] in
                Task { @MainActor in await self?.lostProtection() }
            }
            try await protect()
            loaded = true
            try await reconcile(discover:true,adopt:false,apply:ordering)
        } catch {
            updatePermissions()
            throw error
        }
    }

    private func updatePermissions() {
        accessibilityGranted = AXIsProcessTrusted()
        needsApplications = (try? backend.preferences.read(.apps)) == nil || !backend.recovery.protectedDomains.contains(.apps)
        needsPositions = (try? backend.preferences.read(.positions)) == nil || !backend.recovery.protectedDomains.contains(.positions)
    }

    private func protect() async throws {
        try await backend.recovery.protect()
        guard backend.recovery.journal.records.keys.allSatisfy({
            backend.recovery.protectedDomains.contains(Domain.of($0))
        }) else { throw PreferenceError.protection }
        updatePermissions()
        backend.observe { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
    }

    private func lostProtection() async {
        await serialized { [self] in
            guard !backend.recovery.ready else { return }
            do { try await protect() }
            catch {
                loaded = false
                try await backend.recovery.restore(backend.preferences)
                throw PreferenceError.protection
            }
        }
    }

    func grantAccess(applications: Bool) async {
        guard !isPreview, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await serialized { [self] in
            let permission = applications ? backend.preferences.applications : backend.preferences.positions
            try permission.ensureAccess()
            failureMessage = nil
            if !loaded { try await initialize(); return }
            try await protect()
            try await reconcile(discover:true,adopt:false,apply:ordering)
        }
    }

    private func scheduleRefresh() {
        guard loaded, !stopped else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
            await self?.refresh()
        }
    }

    func refresh(adoptObserved: Bool = true, restoreSaved: Bool = false, retryPendingRestore: Bool = false) async {
        guard started, !isPreview, !stopped, !suspended, !isBusy, loaded || retryPendingRestore else { return }
        await serialized { [self] in
            if retryPendingRestore {
                failureMessage = nil
                if !loaded { try await initialize(); return }
                if !backend.recovery.ready { try await protect() }
            }
            let regained = !accessibilityGranted && AXIsProcessTrusted()
            accessibilityGranted = AXIsProcessTrusted()
            let apply = ordering && (regained || restoreSaved || retryPendingRestore || pendingApply)
            try await reconcile(discover:true,adopt:adoptObserved && !apply,apply:apply)
        }
    }

    private func reconcile(discover: Bool, adopt: Bool, apply: Bool) async throws {
        let before = draft.committed
        let (layout,external) = try await backend.synchronize(before,discover:discover,adopt:adopt)
        guard !stopped else { return }
        let imported = layout.entries.contains { item in
            item.pendingImport == nil && before.entries.contains { $0.id == item.id && $0.pendingImport == true }
        }
        if layout != before { try store.save(layout) }
        needsApplications = !backend.recovery.protectedDomains.contains(.apps) ||
            !backend.current.keys.contains(where:{ $0.hasPrefix("app:") })
        needsPositions = !backend.recovery.protectedDomains.contains(.positions) ||
            !backend.current.keys.contains(where:{ $0.hasPrefix("position:") })
        let savedKeys = Set(layout.entries.compactMap(\.policyKey)).intersection(backend.current.keys)
        try backend.recovery.saved(savedKeys)
        draft.updateCommitted(layout,preservingChanges:draft.hasChanges)
        items = try backend.rows(draft.value)
        if backend.competingManager { failureMessage = L10n.text("status.competingManager"); pendingApply = true; return }
        if failureMessage == L10n.text("status.competingManager") { failureMessage = nil }
        if external || apply || (imported && ordering) { try await applyAccepted() }
    }

    private func applyAccepted() async throws {
        guard backend.canWrite, !reveal.isMenuOpen else { pendingApply = true; return }
        pendingApply = false
        let weatherWasStopped = backend.current["Weather"] == .flag(false)
        let failed = try await backend.apply(draft.committed,order:ordering)
        if backend.current["Weather"] != .flag(true) {
            weatherRefresh?.cancel()
        } else if weatherWasStopped {
            // WeatherMenu may not post a workspace launch notification. Its icon
            // can still be missing from the first placement scan after launch.
            weatherRefresh?.cancel()
            weatherRefresh = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                await self?.refresh()
            }
        }
        if !failed.isEmpty {
            statusMessage = L10n.text("status.partial") + " " + failed.joined(separator:", ")
        } else if statusMessage != L10n.text("status.migrated") {
            statusMessage = nil
        }
        items = try backend.rows(draft.value)
    }

    func runningApplicationsChanged(launchedBundleID: String?) async {
        guard loaded, !isPreview, !stopped else { return }
        if launchedBundleID != nil { backend.invalidateInventory() }
        scheduleRefresh()
    }

    func reorder(from offsets: IndexSet, to destination: Int) {
        guard !isBusy, accessibilityGranted, offsets.count == 1, let source = offsets.first else { return }
        let allRows = displayedItems
        let rows = allRows.prefix { !$0.isPinnedSystemItem }
        guard rows.indices.contains(source), rows[source].canReorder,
              (0...allRows.count).contains(destination) else { return }
        let drop = min(destination, rows.count)
        guard drop != source, drop != source + 1 else { return }
        let id = rows[source].id
        let insertion = drop > source ? drop - 1 : drop
        let remaining = draft.value.entries.filter { $0.id != id }
        let savedIDs = Set(remaining.map(\.id))
        let others = rows.filter { $0.id != id }
        let index = LayoutEditor.insertionIndex(in: remaining,
            displayedIDs: others.map(\.id).filter(savedIDs.contains),
            precedingIDs: Set(others.prefix(insertion).map(\.id)))
        do {
            draft.value = try LayoutEditor.reorder(id, at: index, in: draft.value)
            publishDraft()
        } catch { failureMessage = L10n.text("status.failed") }
    }

    func setVisibility(_ visibility: ItemVisibility, for id: String) {
        guard !isBusy, accessibilityGranted, let item = items.first(where: { $0.id == id }),
              item.visibilityChoices.contains(visibility), item.entry.visibility != visibility else { return }
        do {
            draft.value = try LayoutEditor.setVisibility(visibility, for: id, in: draft.value)
            publishDraft()
        } catch { failureMessage = L10n.text("status.failed") }
    }

    private func publishDraft() {
        items = ItemRegistry.mergingDraft(items, with: draft.value)
    }

    func setHideDelay(_ value: Double) {
        guard !isBusy else { return }
        draft.value.hideDelay = value
        publishDraft()
    }

    func setLaunchAtLogin(_ value: Bool) {
        guard !isBusy else { return }
        draft.value.launchAtLogin = value
        publishDraft()
    }

    func cancelSettings() {
        guard !isBusy else { return }
        draft.cancel()
        publishDraft()
        onDismissSettings?()
    }

    private func setLogin(_ enabled: Bool) async throws {
        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try await SMAppService.mainApp.unregister() }
        guard enabled == (SMAppService.mainApp.status == .enabled) else { throw PreferenceError.verification }
    }

    func confirmSettings() async -> Bool {
        guard loaded, !isBusy, !stopped else { return false }
        if isPreview {
            draft.accept(draft.value)
            publishDraft()
            onDismissSettings?()
            return true
        }
        isBusy = true
        onApplyingSettings?(true)
        defer { isBusy = false; onApplyingSettings?(false) }
        var accepted = false
        await serialized { [self] in
            failureMessage = nil
            try await reconcile(discover:false,adopt:true,apply:false)
            if draft.hasConflict {
                let alert = NSAlert()
                alert.messageText = L10n.text("conflict.title")
                alert.informativeText = L10n.text("conflict.text")
                alert.addButton(withTitle:L10n.text("conflict.mine"))
                alert.addButton(withTitle:L10n.text("conflict.system"))
                if alert.runModal() != .alertFirstButtonReturn { draft.cancel(); publishDraft(); return }
            }
            let document = try draft.value.validated()
            let previousLogin = draft.committed.launchAtLogin
            let loginChanged = previousLogin != document.launchAtLogin
            do { if loginChanged { try await setLogin(document.launchAtLogin) } }
            catch { failureMessage = L10n.text("status.loginFailed"); return }
            do { try store.save(document) }
            catch {
                if loginChanged { try? await setLogin(previousLogin) }
                throw error
            }
            if draft.committed.hideDelay != document.hideDelay {
                run(reveal.setDelay(document.hideDelay,now:now))
            }
            draft.accept(document)
            ordering = true
            statusMessage = nil
            try await applyAccepted()
            accepted = true
            onDismissSettings?()
        }
        return accepted
    }

    var canToggleHidden: Bool { loaded && !stopped && !isBusy && !isPreview && !suspended }

    func toggle() async {
        guard canToggleHidden else { return }
        run(reveal.toggle(now:now))
    }

    func interaction(pointerInside: Bool, menuOpen: Bool) async {
        guard loaded, !isPreview, !suspended else { return }
        run(reveal.setPointerInInteractionRegion(pointerInside,now:now))
        let closing = reveal.isMenuOpen && !menuOpen
        run(reveal.setMenuOpen(menuOpen,now:now))
        if closing && pendingApply { scheduleRefresh() }
    }

    func noteMenuBarActivity() async { run(reveal.noteActivity(now:now)) }

    private func run(_ effects: [RevealController.Effect]) {
        for effect in effects {
            switch effect {
            case .cancelTimer: timer?.cancel(); timer = nil
            case let .schedule(deadline,token):
                timer?.cancel()
                timer = Task { [weak self] in
                    guard let delay = self.map({ max(0,deadline-$0.now) }) else { return }
                    do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                    guard let self else { return }
                    self.run(self.reveal.timerFired(token:token,now:self.now))
                }
            case .showHidden,.hideHidden:
                collapsed = effect == .hideHidden
                generation += 1
                let request = generation
                Task { [weak self] in
                    guard let self else { return }
                    await self.serialized { [self] in
                        guard request == self.generation else { return }
                        self.ordering = true
                        self.backend.coordinator.setExpanded(!self.collapsed)
                        try await self.reconcile(discover:false,adopt:false,apply:true)
                    }
                }
            }
        }
    }

    func suspend(reason: RevealController.SuspensionReason) async {
        guard !isPreview else { return }
        suspended = true
        backend.paused = true
        run(reveal.suspend(reason:reason))
    }

    func resumeLifecycle() async {
        guard !isPreview else { return }
        suspended = false
        backend.paused = false
        run(reveal.resume(now:now))
        await refresh(adoptObserved:false,restoreSaved:true)
    }

    func stop() async {
        stopped = true
        timer?.cancel()
        pending?.cancel()
        weatherRefresh?.cancel()
        polling?.cancel()
        guard !isPreview else { return }
        backend.stopped = true
        await tail?.value
        if loaded { try? await reconcileBeforeExit() }
        do { try await backend.shutdown() }
        catch {
            let alert = NSAlert()
            alert.messageText = L10n.text("status.recovery")
            alert.runModal()
        }
    }

    private func reconcileBeforeExit() async throws {
        let (layout,_) = try await backend.synchronize(draft.committed,discover:false,adopt:true)
        if layout != draft.committed { try store.save(layout) }
        try backend.recovery.saved(Set(layout.entries.compactMap(\.policyKey)).intersection(backend.current.keys))
    }
    func icon(for item: RegistryItem) -> NSImage? {
        if isPreview && item.id == "app:mail" { return icon(bundleID: "com.apple.mail") }
        if item.entry.bundleID == ItemRegistry.organizerBundleID {
            return MenuBarControlIcon.collapsed
        }
        if item.entry.bundleID.hasPrefix("com.apple.") {
            let symbol = SystemMenuItemKind.symbol(forPositionID: item.id) ??
                SystemMenuItemKind.identify(bundleID: item.entry.bundleID,
                    metadata: [item.entry.name])?.symbol ?? "menubar.rectangle"
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return icon(bundleID: item.entry.bundleID)
    }

    private func icon(bundleID: String) -> NSImage? {
        if let value = icons[bundleID] { return value }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = image
        return image
    }

    func requestAccessibility() {
        guard !isPreview else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
