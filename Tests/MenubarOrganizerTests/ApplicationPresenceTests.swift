import XCTest
import OrganizerCore
@testable import MenubarOrganizer

final class ApplicationPresenceTests: XCTestCase {
    private let app = LayoutEntry(id: "offline:org.example", bundleID: "org.example",
                                  name: "Example", group: .alwaysHidden)
    private let other = LayoutEntry(id: "app:org.other", bundleID: "org.other", name: "Other")

    @MainActor
    func testNativeCatalogForgetsAnUninstalledBundleOnRefresh() async throws {
        let id = "local.menubarorganizer.missing." + UUID().uuidString
        let missing = LayoutEntry(id: "offline:" + id, bundleID: id, name: "Uninstalled")
        let backend = NativeBackend()
        let first = try backend.catalog(LayoutDocument(entries: [missing]), observations: [], now: 0)
        XCTAssertEqual(first.entries, [missing])
        let second = try backend.catalog(first, observations: [], now: 5)
        XCTAssertTrue(second.entries.isEmpty)
        XCTAssertTrue(try backend.rows(second).isEmpty)
        XCTAssertTrue(try backend.catalog(second, observations: [], now: 10).entries.isEmpty)
    }

    func testUninstallDeletesSavedEntriesAndDraftWithoutChangingOtherRows() throws {
        let clock = LayoutEntry(id: "system-position:module:Clock",
                                bundleID: "com.apple.MenuBarAgent", name: "Clock")
        let organizer = LayoutEntry(id: "control", bundleID: ItemRegistry.organizerBundleID, name: "Organizer")
        var layout = LayoutDocument(entries: [other, app, organizer, clock])
        var draft = LayoutDraft(layout)
        draft.value.entries[0].group = .hidden
        var check = ApplicationPresence()
        for time in [0.0, 4.9, 5] {
            check.removeUninstalled(from: &layout, active: [], now: time, installed: { $0 == "org.other" })
            if time < 5 { XCTAssertEqual(layout, draft.committed) }
        }
        XCTAssertEqual(layout.entries, [other, organizer, clock])
        draft.updateCommitted(layout, preservingChanges: true)
        XCTAssertEqual(draft.value.entries.map(\.id), layout.entries.map(\.id))
        XCTAssertEqual(draft.value.entries.first?.group, .hidden)
        draft.cancel()
        XCTAssertEqual(draft.value, layout)
        let returned = DiscoveredItem(bundleID: app.bundleID, identifier: nil, name: app.name)
        let snapshot = try ItemRegistry.reconcile([returned], with: layout)
        XCTAssertEqual(snapshot.layout.entries.last?.bundleID, app.bundleID)
        XCTAssertEqual(snapshot.layout.entries.last?.group, .visible)
    }

    func testUpdateResetsMissingIntervalAndQuitKeepsInstalledApplication() {
        var layout = LayoutDocument(entries: [app])
        var check = ApplicationPresence()
        for time in [0.0, 3, 10, 12, 20, 40] {
            check.removeUninstalled(from: &layout, active: [], now: time,
                                    installed: { _ in time == 3 || time >= 20 })
            XCTAssertEqual(layout.entries, [app])
        }
    }

    func testLinkedIconsRemainWhileOwnerIsInstalledOrHelperIsRunningThenLeaveTogether() {
        var helper = LayoutEntry(id: "helper", bundleID: "org.example.helper",
                                 name: "Helper", group: app.group)
        helper.ownerID = app.bundleID
        var layout = LayoutDocument(entries: [app, helper])
        var check = ApplicationPresence()
        for time in [0.0, 6, 12, 18, 24] {
            let active: Set<String> = (12...18).contains(time) ? [helper.bundleID] : []
            check.removeUninstalled(from: &layout, active: active, now: time,
                                    installed: { $0 == self.app.bundleID && time < 12 })
            XCTAssertEqual(layout.entries, [app, helper])
        }
        check.removeUninstalled(from: &layout, active: [], now: 30, installed: { _ in false })
        XCTAssertTrue(layout.entries.isEmpty)
    }
}
