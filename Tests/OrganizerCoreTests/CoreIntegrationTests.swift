import XCTest
@testable import OrganizerCore

final class CoreIntegrationTests: XCTestCase {
    func testVersionOneBackupAndDeferredMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let store = LayoutStore(url:dir.appendingPathComponent("layout.json"))
        let old = Data(#"{"version":1,"hideDelay":3,"launchAtLogin":true,"entries":[{"id":"x","name":"App","bundleID":"owner","group":"hidden"},{"id":"system-position:module:Sound","name":"Sound","bundleID":"com.apple.MenuBarAgent","group":"visible"}]}"#.utf8)
        try old.write(to:store.url)
        let result = try store.load()
        guard case .migrated(let copy) = result.status else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf:copy),old)
        var doc = result.document
        XCTAssertEqual(doc.version,LayoutDocument.currentVersion)
        XCTAssertEqual(doc.hideDelay,3)
        XCTAssertTrue(doc.launchAtLogin)
        var coordinator = LayoutCoordinator()
        _ = coordinator.observe(["Sound":.bits(0)],layout:&doc)
        XCTAssertTrue(doc.entries[1].showWhenActive)
        XCTAssertEqual(doc.entries[0].pendingImport,true)
        _ = coordinator.observe(["app:owner":.flag(false)],layout:&doc)
        XCTAssertEqual(doc.entries[0].group,.alwaysHidden)
        doc = try LayoutEditor.setVisibility(.hidden, for: "x", in:doc)
        try store.save(doc)
        var reloaded = try store.load().document
        var next = LayoutCoordinator()
        _ = next.observe(["app:owner":.flag(false)],layout:&reloaded)
        XCTAssertEqual(reloaded.entries[0].group,.hidden)
        XCTAssertEqual(try store.load().status,.loaded)
    }

    func testManualControlPositionSurvivesToggleAndReload() throws {
        let control = LayoutEntry(id:"button",bundleID:ItemRegistry.organizerBundleID,name:"…")
        let wifi = LayoutEntry(id:"system-position:module:WiFi",bundleID:"com.apple.MenuBarAgent",name:"Wi-Fi")
        let battery = LayoutEntry(id:"system-position:module:Battery",bundleID:"com.apple.MenuBarAgent",name:"Battery")
        let temporary = LayoutEntry(id:"extra",bundleID:"extra",name:"Extra",group:.hidden)
        let original = LayoutDocument(entries:[control,wifi,battery,temporary])
        let observed = [wifi.id, control.id, battery.id]
        let moved = try LayoutEditor.adoptObservedOrder(observed, in:original)
        let saved = try JSONDecoder().decode(LayoutDocument.self,from:JSONEncoder().encode(moved))
        var coordinator = LayoutCoordinator()
        for expanded in [false,true,false,true,false] {
            coordinator.setExpanded(expanded)
            let visible = saved.entries.filter {
                MenuPolicy.desired($0,expanded:coordinator.expanded,suppressed:[]) != .off
            }.map(\.id)
            XCTAssertEqual(MenuPolicy.order(saved).filter(visible.contains),expanded ? observed + [temporary.id] : observed)
        }
        XCTAssertNil(control.policyKey)
    }

    func testSettingsCanPlaceControlAtEitherEndWithoutChangingGroups() throws {
        let control = LayoutEntry(id:"button",bundleID:ItemRegistry.organizerBundleID,name:"…")
        let app = LayoutEntry(id:"a",bundleID:"app",name:"App")
        let hidden = LayoutEntry(id:"h",bundleID:"hidden",name:"Hidden",group:.hidden)
        let original = LayoutDocument(entries:[control,app,hidden])
        let right = try LayoutEditor.reorder(control.id, at: 1, in:original)
        XCTAssertEqual(MenuPolicy.order(right),["a","button","h"])
        let left = try LayoutEditor.reorder(control.id, at: 0, in:right)
        XCTAssertEqual(MenuPolicy.order(left),["button","a","h"])
        XCTAssertEqual(left,original)
    }

    func testWholeApplicationPolicy() throws {
        var a = LayoutEntry(id:"a",bundleID:"one",name:"One")
        var b = LayoutEntry(id:"b",bundleID:"helper",name:"Two")
        a.ownerID = "primary"
        b.ownerID = "primary"
        var doc = LayoutDocument(entries:[a,b,.init(id:"button",bundleID:ItemRegistry.organizerBundleID,name:"…"),
                                          .init(id:"c",bundleID:"fixed",name:"C")])
        doc = try LayoutEditor.setVisibility(.hidden, for: "b", in:doc)
        XCTAssertEqual(MenuPolicy.order(doc),["a","b","button","c"])
        doc = try LayoutEditor.setVisibility(.alwaysHidden, for: "a", in:doc)
        XCTAssertEqual(MenuPolicy.order(doc),["button","c"])
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.alwaysHidden, for: "button", in:doc))
    }

    func testVersionTwoMigrationKeepsExpandedOrderWithoutReimporting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = LayoutStore(url: dir.appendingPathComponent("layout.json"))
        var sound = LayoutEntry(id: "system-position:module:Sound", bundleID: "com.apple.MenuBarAgent",
                                name: "Sound", group: .hidden)
        sound.showWhenActive = true
        let legacy = LayoutDocument(version: 2, entries: [
            .init(id: "a", bundleID: "a", name: "A"),
            .init(id: "x", bundleID: "x", name: "X", group: .alwaysHidden),
            sound, .init(id: "button", bundleID: ItemRegistry.organizerBundleID, name: "…"),
            .init(id: "b", bundleID: "b", name: "B", group: .hidden)
        ])
        let bytes = try JSONEncoder().encode(legacy)
        try bytes.write(to: store.url)
        let result = try store.load()
        guard case .migrated(let copy) = result.status else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(result.document.entries.map(\.id), [sound.id, "b", "a", "button", "x"])
        XCTAssertEqual(result.document.entries.first, sound)
        XCTAssertTrue(result.document.entries.allSatisfy { $0.pendingImport == nil })
        let mixed = try LayoutEditor.reorder("button", at: 1, in: result.document)
        try store.save(mixed)
        XCTAssertEqual(try store.load().document, mixed)
        XCTAssertEqual(try store.load().status, .loaded)
    }

    func testMixedOrderStaysStableAcrossVisibilityChangesAndExternalDrag() throws {
        let a = LayoutEntry(id: "a", bundleID: "a", name: "A")
        let b = LayoutEntry(id: "b", bundleID: "b", name: "B", group: .hidden)
        let c = LayoutEntry(id: "c", bundleID: "c", name: "C")
        let d = LayoutEntry(id: "d", bundleID: "d", name: "D", group: .alwaysHidden)
        let doc = LayoutDocument(entries: [a, b, d, c])
        XCTAssertEqual(MenuPolicy.order(doc), ["a", "b", "c"])
        let expandedDrag = try LayoutEditor.adoptObservedOrder(["b", "c", "a"], in: doc)
        XCTAssertEqual(expandedDrag.entries, [b, c, d, a])
        let collapsedDrag = try LayoutEditor.adoptObservedOrder(["a", "c"], in: expandedDrag)
        XCTAssertEqual(collapsedDrag.entries, [b, a, d, c])
        let revealed = try LayoutEditor.setVisibility(.visible, for: "d", in: collapsedDrag)
        XCTAssertEqual(MenuPolicy.order(revealed), ["b", "a", "d", "c"])
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.activity, for: "a", in: doc))
    }
}
