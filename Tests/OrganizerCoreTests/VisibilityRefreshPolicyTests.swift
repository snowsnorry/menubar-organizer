import XCTest
@testable import OrganizerCore

final class VisibilityRefreshPolicyTests: XCTestCase {
    func testCrashWindowsAndConflicts() throws {
        let baseline: Preferences = ["WiFi":.absent,"Sound":.bits(16),"app:owner":.flag(true),"position:one":.weight(123.25)]
        let writes: Preferences = ["WiFi":.bits(8),"Sound":.bits(24),"app:owner":.flag(false),"position:one":.weight(123.75)]
        var j = RecoveryJournal()
        try j.prepare(writes,current:baseline)
        let bytes = try JSONEncoder().encode(j)
        var replay = try JSONDecoder().decode(RecoveryJournal.self,from:bytes)
        XCTAssertTrue(replay.restoration(baseline).isEmpty)
        XCTAssertEqual(replay.restoration(writes),baseline)
        var changed = writes
        changed["Sound"] = .bits(0)
        changed["position:one"] = .weight(100)
        changed["WiFi"] = nil
        replay.reconcile(changed)
        XCTAssertEqual(replay.restoration(changed),["app:owner":.flag(true)])
        XCTAssertEqual(replay.external,["Sound":.bits(0)])
        replay.reconcile(["app:owner":.flag(true)])
        XCTAssertEqual(Set(replay.records.keys),["WiFi"])
        XCTAssertEqual(replay.restoration(writes),["WiFi":.absent])
        replay.reconcile(baseline)
        XCTAssertTrue(replay.records.isEmpty)
    }

    func testExitIsNotAUserEnableOnNextLaunch() throws {
        let baseline: Preferences = ["app:test":.flag(true),"Bluetooth":.bits(18),"position:one":.weight(123)]
        let changed: Preferences = ["app:test":.flag(false),"Bluetooth":.bits(24),"position:one":.weight(456)]
        var j = RecoveryJournal()
        try j.prepare(changed,current:baseline)
        j.reconcile(changed)
        try j.prepare(j.restoration(changed),current:changed)
        XCTAssertEqual(j.restoration(changed),baseline)
        j.reconcile(baseline)
        XCTAssertTrue(j.records.isEmpty)
        XCTAssertTrue(j.external.isEmpty)
    }

    func testSecondWriteCrashBeforeAndAfterEffect() throws {
        var j = RecoveryJournal()
        try j.prepare(["Sound":.bits(24)],current:["Sound":.bits(0)])
        j.reconcile(["Sound":.bits(24)])
        try j.prepare(["Sound":.bits(16)],current:["Sound":.bits(24)])
        for side in [24,16] {
            XCTAssertEqual(j.restoration(["Sound":.bits(side)]),["Sound":.bits(0)])
        }
        XCTAssertThrowsError(try j.prepare(["Sound":.bits(0)],current:["Sound":.bits(2)]))
    }
}
