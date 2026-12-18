import XCTest
import OrganizerCore
@testable import MenubarOrganizer

@MainActor
final class UnifiedSettingsTests: XCTestCase {
    func testSiriUsesSeparateRecoveryDomainAndDoesNotAffectOtherExtras() async throws {
        XCTAssertEqual(Domain.of("Siri"), .siri)
        XCTAssertNotEqual(Domain.of("Siri"), Domain.of("VPN"))
        XCTAssertNotEqual(Domain.of("Siri"), Domain.of("TimeMachine"))
        XCTAssertFalse(MenuPolicy.modules.contains("Siri"))
        var journal = RecoveryJournal()
        let current: Preferences = ["Siri": .flag(false), "VPN": .flag(true), "TimeMachine": .flag(false)]
        try journal.prepare(["Siri": .flag(true)], current: current)
        var changed = current
        changed["Siri"] = .flag(true)
        journal.reconcile(changed)
        XCTAssertEqual(journal.restoration(changed), ["Siri": .flag(false)])
        journal.reconcile(current)
        XCTAssertTrue(journal.records.isEmpty)
    }

    func testMenuChoicesAndInPlaceChange() async throws {
        let model = SettingsModel(preview: true)
        await model.start()
        let order = model.displayedItems.map(\.id)
        let sound = try XCTUnwrap(model.items.first { $0.entry.supportsActivity })
        let chat = try XCTUnwrap(model.items.first { $0.id == "app:chat" })
        let control = try XCTUnwrap(model.items.first { $0.id == "control" })
        XCTAssertEqual(sound.visibilityChoices, [.visible, .hidden, .activity, .alwaysHidden])
        XCTAssertEqual(chat.visibilityChoices, [.visible, .hidden, .alwaysHidden])
        XCTAssertEqual(control.visibilityChoices, [])
        XCTAssertTrue(control.canReorder)
        model.setVisibility(.alwaysHidden, for: control.id)
        model.setVisibility(.activity, for: chat.id)
        XCTAssertEqual(model.items.first { $0.id == control.id }?.entry.visibility, .visible)
        XCTAssertEqual(model.items.first { $0.id == chat.id }?.entry.visibility, .hidden)
        for choice in sound.visibilityChoices {
            model.setVisibility(choice, for: sound.id)
            XCTAssertEqual(model.items.first { $0.id == sound.id }?.entry.visibility, choice)
            XCTAssertEqual(model.displayedItems.map(\.id), order)
        }
    }

    func testDragAcrossModesPreservesVisibilityAndHiddenSlots() async throws {
        let model = SettingsModel(preview: true)
        await model.start()
        let ids = model.displayedItems.map(\.id)
        let last = try XCTUnwrap(model.displayedItems.last)
        XCTAssertEqual(last.entry.visibility, .alwaysHidden)
        model.reorder(from: [ids.count - 1], to: 0)
        XCTAssertEqual(model.displayedItems.map(\.id), [last.id] + ids.dropLast())
        XCTAssertEqual(model.displayedItems.first?.entry.visibility, .alwaysHidden)
        model.setVisibility(.visible, for: last.id)
        XCTAssertEqual(model.displayedItems.first?.id, last.id)
        let control = try XCTUnwrap(model.displayedItems.firstIndex { $0.id == "control" })
        model.reorder(from: [control], to: ids.count)
        XCTAssertEqual(model.displayedItems.last?.id, "control")
        XCTAssertEqual(model.displayedItems.last?.entry.visibility, .visible)
    }

    func testOnlyOKCommitsEditedRowsAndPreferences() async throws {
        let model = SettingsModel(preview: true)
        await model.start()
        let initial = model.displayedItems
        let first = try XCTUnwrap(initial.first)
        let delay = model.hideDelay
        let login = model.launchAtLogin
        func edit() {
            model.setVisibility(.alwaysHidden, for: first.id)
            model.reorder(from: [0], to: initial.count)
            model.setHideDelay(12)
            model.setLaunchAtLogin(!login)
        }
        edit()
        XCTAssertEqual(model.displayedItems.last?.id, first.id)
        model.cancelSettings()
        XCTAssertEqual(model.displayedItems, initial)
        XCTAssertEqual(model.hideDelay, delay)
        XCTAssertEqual(model.launchAtLogin, login)
        edit()
        let accepted = await model.confirmSettings()
        XCTAssertTrue(accepted)
        model.setVisibility(.visible, for: first.id)
        model.cancelSettings()
        XCTAssertEqual(model.displayedItems.last?.entry.visibility, .alwaysHidden)
        XCTAssertEqual(model.hideDelay, 12)
        XCTAssertEqual(model.launchAtLogin, !login)
    }
}
