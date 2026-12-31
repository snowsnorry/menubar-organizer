import XCTest
import OrganizerCore
@testable import MenubarOrganizer

final class ApplicationRegistryTests: XCTestCase {
    private typealias Row = ApplicationRegistry.Row
    private let owner = "com.example.DockFocus"
    private let old = "file:///build/dist/DockFocus.app/Contents/MacOS/DockFocus"
    private let installed = URL(fileURLWithPath: "/Applications/DockFocus.app/Contents/MacOS/DockFocus")
    private var binary: Row { ["adhocBinary":["_0":["relative":old]]] }
    private var bundle: Row { ["bundle":["_0":owner]] }
    private var key: String { "appBinding:" + owner }

    private func data(_ locations: [Row], enabled: Bool = true, extra: [Row] = []) throws -> Data {
        let row: Row = ["location":bundle, "isAllowed":enabled, "menuItemLocations":locations, "unknown":42]
        return try PropertyListSerialization.data(fromPropertyList:[bundle,row] + extra, format:.binary, options:0)
    }

    private func rows(_ data: Data) throws -> [Row] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from:data, format:nil) as? [Row])
    }

    func testMovedBuildCanHideRevealAndRestoreAfterCrash() throws {
        let original = try data([binary])
        let registry = try ApplicationRegistry(original)
        let binding = try XCTUnwrap(registry.bindingForMovedApp(owner:owner, executable:installed))
        XCTAssertEqual(Domain.of(key), .apps)
        let visible = try ApplicationRegistry(registry.updating([key:binding]))
        XCTAssertEqual(visible.flags, registry.flags)
        XCTAssertEqual(visible.bindings[key], binding)
        let flag = "app:" + owner
        let patch: Preferences = [key:binding, flag:.flag(false)]
        var journal = RecoveryJournal()
        try journal.prepare(patch, current:registry.values)
        let hidden = try registry.updating(patch)
        let row = try rows(hidden)[1]
        XCTAssertEqual(row["isAllowed"] as? Bool, false)
        XCTAssertTrue((row["menuItemLocations"] as? NSArray)?.isEqual(to:[binary,bundle]) == true)
        let after = try ApplicationRegistry(hidden)
        XCTAssertNil(after.bindingForMovedApp(owner:owner, executable:installed))
        let revealed = try ApplicationRegistry(after.updating([flag:.flag(true)]))
        XCTAssertEqual(revealed.bindings[key], binding)
        let current = revealed.values
        var replay = try JSONDecoder().decode(RecoveryJournal.self, from:JSONEncoder().encode(journal))
        replay.reconcile(current)
        XCTAssertEqual(Set(replay.records.keys), [key])
        let restored = try revealed.updating(replay.restoration(current))
        XCTAssertEqual(try rows(restored) as NSArray, try rows(original) as NSArray)
    }

    func testAlreadyDisabledFlagAndExternalRegistrationChange() throws {
        let registry = try ApplicationRegistry(data([binary],enabled:false))
        let binding = try XCTUnwrap(registry.bindingForMovedApp(owner:owner, executable:installed))
        var journal = RecoveryJournal()
        try journal.prepare([key:binding], current:registry.bindings)
        let updated = try ApplicationRegistry(registry.updating([key:binding]))
        journal.reconcile(updated.bindings)
        let external = try ApplicationRegistry(data([binary,bundle,["bundle":["_0":"new.helper"]]],enabled:false))
        XCTAssertThrowsError(try external.updating(journal.restoration(updated.bindings)))
        journal.reconcile(external.bindings)
        XCTAssertTrue(journal.records.isEmpty)
        XCTAssertTrue(journal.external.isEmpty)
    }

    func testNeverRebindUnchangedAmbiguousOrUnknownLocations() throws {
        let registry = try ApplicationRegistry(data([binary]))
        XCTAssertNil(registry.bindingForMovedApp(owner:owner, executable:try XCTUnwrap(URL(string:old))))
        XCTAssertNil(registry.bindingForMovedApp(owner:owner, executable:installed.deletingLastPathComponent().appendingPathComponent("Helper")))
        let helper: Row = ["bundle":["_0":"helper"]]
        for locations in [[binary,helper], [binary,binary], [bundle], [binary.merging(["future":true]) { _,b in b }]] {
            let other = try ApplicationRegistry(data(locations))
            XCTAssertNil(other.bindingForMovedApp(owner:owner, executable:installed))
        }
        let other: Row = ["bundle":["_0":"other"]]
        let conflict: Row = ["adhocBinary":["_0":["relative":installed.absoluteString]]]
        let shared = try ApplicationRegistry(data([binary], extra:[other,["location":other, "isAllowed":true, "menuItemLocations":[conflict]]]))
        XCTAssertNil(shared.bindingForMovedApp(owner:owner, executable:installed))
    }
}
