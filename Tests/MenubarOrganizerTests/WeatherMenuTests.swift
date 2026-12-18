import XCTest
import OrganizerCore
@testable import MenubarOrganizer

@MainActor
final class WeatherMenuTests: XCTestCase {
    private let running: Preferences = ["Weather": .flag(true)]
    private let stopped: Preferences = ["Weather": .flag(false)]
    private let disabled: Preferences = ["Weather": .absent]
    private var layout = LayoutDocument(entries: [
        LayoutEntry(id: ItemRegistry.weatherPositionID, bundleID: ItemRegistry.weatherBundleID,
                    name: "Weather", group: .hidden)
    ])

    func testWeatherUsesProcessStateOnlyWithEnabledSystemSwitch() async throws {
        XCTAssertEqual(Domain.of("Weather"), .weather)
        XCTAssertFalse(MenuPolicy.modules.contains("Weather"))
        for live in [true, false] {
            XCTAssertEqual(try WeatherMenu.state(setting: 2, running: live), .flag(live))
            XCTAssertEqual(try WeatherMenu.state(setting: 8, running: live), .absent)
        }
        for value: NSNumber? in [nil, 2.5, 128, true] {
            XCTAssertThrowsError(try WeatherMenu.state(setting: value, running: true))
        }
    }

    func testWeatherCollapseRevealAndRecovery() async throws {
        var coordinator = LayoutCoordinator()
        var journal = RecoveryJournal()
        _ = coordinator.observe(running, layout: &layout)
        let hide = coordinator.changes(for: layout, current: running)
        XCTAssertEqual(hide, stopped)
        try journal.prepare(hide, current: running)
        journal.reconcile(stopped)
        XCTAssertEqual(journal.restoration(stopped), running)
        coordinator.acknowledge(hide)
        XCTAssertTrue(coordinator.observe(stopped, layout: &layout).isEmpty)
        coordinator.setExpanded(true)
        let show = coordinator.changes(for: layout, current: stopped)
        XCTAssertEqual(show, running)
        try journal.prepare(show, current: stopped)
        journal.reconcile(running)
        XCTAssertTrue(journal.records.isEmpty)
        coordinator.acknowledge(show)
        coordinator.setExpanded(false)
        XCTAssertEqual(coordinator.changes(for: layout, current: running), stopped)
        XCTAssertEqual(layout.entries[0].visibility, .hidden)
    }

    func testWeatherDisabledInSystemWhileCollapsedCancelsRestore() async throws {
        var journal = RecoveryJournal()
        try journal.prepare(stopped, current: running)
        journal.reconcile(stopped)
        journal.reconcile(disabled)
        XCTAssertTrue(journal.records.isEmpty)
        XCTAssertTrue(journal.restoration(disabled).isEmpty)
        var coordinator = LayoutCoordinator()
        _ = coordinator.observe(stopped, layout: &layout)
        _ = coordinator.observe(disabled, layout: &layout, external: journal.external)
        coordinator.setExpanded(true)
        XCTAssertTrue(coordinator.changes(for: layout, current: disabled).isEmpty)
    }

    func testWeatherProcessRestartDoesNotOverwriteUserChoice() async throws {
        var coordinator = LayoutCoordinator()
        layout.entries[0].group = .alwaysHidden
        _ = coordinator.observe(stopped, layout: &layout)
        XCTAssertEqual(coordinator.observe(running, layout: &layout), ["Weather"])
        XCTAssertEqual(layout.entries[0].visibility, .alwaysHidden)
        coordinator.setExpanded(true)
        XCTAssertEqual(coordinator.changes(for: layout, current: running), stopped)
    }

    func testWeatherImportDuringLoginDoesNotSaveAlwaysHidden() async throws {
        var coordinator = LayoutCoordinator()
        layout.entries[0].group = .visible
        layout.entries[0].pendingImport = true
        _ = coordinator.observe(stopped, layout: &layout)
        XCTAssertNil(layout.entries[0].pendingImport)
        XCTAssertEqual(layout.entries[0].visibility, .visible)
    }
}
