import XCTest
@testable import OrganizerCore

final class LayoutCoordinatorTests: XCTestCase {
    func testSiriImportRevealCollapseAndExternalChange() throws {
        var siri = LayoutEntry(id: ItemRegistry.siriPositionID, bundleID: "com.apple.systemuiserver", name: "Siri")
        siri.pendingImport = true
        var layout = LayoutDocument(entries: [siri])
        var coordinator = LayoutCoordinator()
        let off: Preferences = ["Siri": .flag(false)], on: Preferences = ["Siri": .flag(true)]
        _ = coordinator.observe(off, layout: &layout)
        XCTAssertEqual(layout.entries.first?.visibility, .alwaysHidden)
        coordinator.setExpanded(true)
        XCTAssertTrue(coordinator.changes(for: layout, current: off).isEmpty)
        layout = try LayoutEditor.setVisibility(.hidden, for: siri.id, in: layout)
        XCTAssertEqual(coordinator.changes(for: layout, current: off), on)
        coordinator.acknowledge(on)
        coordinator.setExpanded(false)
        XCTAssertEqual(coordinator.changes(for: layout, current: on), off)
        coordinator.acknowledge(off)
        XCTAssertEqual(coordinator.observe(on, layout: &layout), ["Siri"])
        XCTAssertEqual(layout.entries.first?.visibility, .visible)
        XCTAssertEqual(coordinator.observe(off, layout: &layout), ["Siri"])
        XCTAssertEqual(layout.entries.first?.visibility, .hidden)
    }

    func testExternalHideSurvivesOpenRevealAndNextRevealIsTemporary() {
        var doc = LayoutDocument(entries:[.init(id:"a",bundleID:"test",name:"Test")])
        var c = LayoutCoordinator()
        c.setExpanded(true)
        let on: Preferences = ["app:test":.flag(true)], off: Preferences = ["app:test":.flag(false)]
        _ = c.observe(on,layout:&doc)
        _ = c.observe(off,layout:&doc)
        XCTAssertEqual(doc.entries[0].group,.hidden)
        XCTAssertTrue(c.changes(for:doc,current:off).isEmpty)
        c.setExpanded(false)
        c.setExpanded(true)
        XCTAssertEqual(c.changes(for:doc,current:off),on)
        c.acknowledge(on)
        XCTAssertTrue(c.observe(on,layout:&doc).isEmpty)
        XCTAssertEqual(c.base,off)
        XCTAssertEqual(doc.entries[0].group,.hidden)
        c.setExpanded(false)
        XCTAssertEqual(c.changes(for:doc,current:on),off)
    }

    func testExternalConditionalAndEnableUpdateBaseWithoutEcho() {
        var doc = LayoutDocument(entries:[.init(id:"system-position:module:Sound",bundleID:"com.apple.MenuBarAgent",name:"Sound",group:.hidden)])
        var c = LayoutCoordinator()
        _ = c.observe(["Sound":.bits(16)],layout:&doc)
        c.acknowledge(["Sound":.bits(24)])
        _ = c.observe(["Sound":.bits(0)],layout:&doc)
        XCTAssertTrue(doc.entries[0].showWhenActive)
        XCTAssertEqual(c.base["Sound"],.bits(0))
        c.setExpanded(true)
        XCTAssertEqual(c.changes(for:doc,current:["Sound":.bits(0)]),["Sound":.bits(16)])
        _ = c.observe(["Sound":.bits(16)],layout:&doc)
        XCTAssertFalse(doc.entries[0].showWhenActive)
        XCTAssertEqual(doc.entries[0].group,.visible)
    }

    func testHiddenAlwaysStaysHiddenAndMissingOwnersDoNotChange() {
        var doc = LayoutDocument(entries:[.init(id:"a",bundleID:"app",name:"App",group:.alwaysHidden)])
        var coordinator = LayoutCoordinator()
        let current: Preferences = ["app:app":.flag(true)]
        _ = coordinator.observe(current,layout:&doc)
        for state in [false,true] {
            coordinator.setExpanded(state)
            XCTAssertEqual(coordinator.changes(for:doc,current:current),["app:app":.flag(false)])
            XCTAssertEqual(coordinator.changes(for:doc,current:[:]),[:])
        }
    }

    func testDraftConflictAndUntouchedFields() {
        var initial = LayoutDocument(entries:[.init(id:"a",bundleID:"one",name:"A"),.init(id:"b",bundleID:"two",name:"B")])
        var draft = LayoutDraft(initial)
        draft.value.entries[0].group = .alwaysHidden
        initial.entries[0].group = .hidden
        initial.entries[1].group = .hidden
        draft.updateCommitted(initial,preservingChanges:true)
        XCTAssertTrue(draft.hasConflict)
        XCTAssertEqual(draft.value.entries.map(\.group),[.alwaysHidden,.hidden])
        draft.cancel()
        XCTAssertEqual(draft.value,initial)
    }
}
