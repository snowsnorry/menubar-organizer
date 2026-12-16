import XCTest
import OrganizerCore
@testable import MenubarOrganizer

@MainActor
final class SystemUIServerExtrasTests: XCTestCase {
    func testUpgradeKeepsReceiptUntilVerified() async throws {
        let tm = "com.apple.menuextra.TimeMachine"
        var receipts = Set([tm])
        var present = false
        var verified = false
        let api = SystemUIServerExtras.API(handle:{ _ in present ? 1 : nil },add:{ _ in present = true; return 0 })
        let extras = SystemUIServerExtras(api:api,bundles:[tm:[URL(fileURLWithPath:"/test.menu")]],inventory:{ _ in
            verified ? [DiscoveredItem(bundleID:"com.apple.systemuiserver",identifier:nil,name:"Time Machine",
                                        positionTableKey:"status:com.apple.systemuiserver::"+tm)] : []
        },pause:{},receiptStore:.init(load:{ receipts },save:{ receipts = $0 }))
        do { try await extras.restoreAll(); XCTFail() } catch {}
        XCTAssertTrue(present)
        XCTAssertEqual(receipts,[tm])
        verified = true
        try await extras.restoreAll()
        XCTAssertTrue(receipts.isEmpty)
    }

    func testGroupRegistryPreservesUnknownFieldsAndRejectsSharedHelpers() throws {
        func pair(_ id: String,_ child: String) -> [[String:Any]] {
            let key = ["bundle":["_0":id]]
            return [key,["location":key,"isAllowed":true,"futureField":42,
                         "menuItemLocations":[["bundle":["_0":child]]]]]
        }
        let rows = pair("owner","helper") + pair("one","shared") + pair("two","shared") +
            pair(ItemRegistry.organizerBundleID,"protected")
        let data = try PropertyListSerialization.data(fromPropertyList:rows,format:.binary,options:0)
        let registry = try ApplicationRegistry(data)
        XCTAssertEqual(registry.flags,["app:owner":.flag(true)])
        XCTAssertEqual(registry.owners["helper"],"owner")
        XCTAssertThrowsError(try registry.updating(["app:one":.flag(false)]))
        let changed = try registry.updating(["app:owner":.flag(false)])
        let result = try XCTUnwrap(try PropertyListSerialization.propertyList(from:changed,format:nil) as? [[String:Any]])
        XCTAssertEqual(result[1]["futureField"] as? Int,42)
        XCTAssertEqual(result[1]["isAllowed"] as? Bool,false)
        XCTAssertEqual(result[3]["isAllowed"] as? Bool,true)
    }

    func testRegisteredChildDoesNotDisableUniqueParent() throws {
        let parent = ["bundle":["_0":"parent"]]
        let helper = ["bundle":["_0":"helper"]]
        let rows: [[String:Any]] = [parent,["location":parent,"isAllowed":true,"menuItemLocations":[parent,helper]],
                                   helper,["location":helper,"isAllowed":true,"menuItemLocations":[helper]]]
        let registry = try ApplicationRegistry(PropertyListSerialization.data(fromPropertyList:rows,format:.binary,options:0))
        XCTAssertEqual(registry.flags,["app:parent":.flag(true)])
        XCTAssertNil(registry.owners["helper"])
    }

    func testExclusiveWriterAndUnknownJournal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let first = RecoverySession(directory:dir), second = RecoverySession(directory:dir)
        try first.acquire()
        XCTAssertThrowsError(try second.acquire())
        XCTAssertFalse(first.ready)
        first.release()
        let bytes = Data("invalid".utf8)
        let url = dir.appendingPathComponent("recovery.json")
        try bytes.write(to:url)
        XCTAssertThrowsError(try second.acquire())
        XCTAssertEqual(try Data(contentsOf:url),bytes)
    }
}
