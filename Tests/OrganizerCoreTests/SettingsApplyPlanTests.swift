import XCTest
@testable import OrganizerCore

final class SettingsApplyPlanTests: XCTestCase {
    func testNativeModesAndUnknownValues() {
        for (key,enabled,disabled) in [("Bluetooth",18,24),("Battery",18,24),("Sound",16,24),("AirDrop",2,8),
                                      ("KeyboardBrightness",3,9),("UserSwitcher",18,24)] {
            XCTAssertEqual(MenuPolicy.encode(.off,key:key,base:.bits(enabled)),.bits(disabled))
            XCTAssertEqual(MenuPolicy.encode(.on,key:key,base:.bits(disabled)),.bits(enabled))
            XCTAssertNil(MenuPolicy.encode(.off,key:key,base:.bits(2048)))
        }
        XCTAssertEqual(MenuPolicy.encode(.off,key:"WiFi",base:.absent),.bits(8))
        XCTAssertEqual(MenuPolicy.encode(.on,key:"WiFi",base:.absent),.absent)
        XCTAssertNil(MenuPolicy.encode(.active,key:"Battery",base:.bits(18)))
        XCTAssertEqual(MenuPolicy.system.count,14)
    }

    func testAllGroupsAndModes() throws {
        for (key,n) in [("FocusModes",2),("Display",2),("Sound",0),("ScreenMirroring",0)] {
            let id = try XCTUnwrap(MenuPolicy.system.first { $0.value.key == key }?.key)
            var entry = LayoutEntry(id:id,bundleID:"com.apple.MenuBarAgent",name:key,group:.hidden)
            XCTAssertTrue(entry.supportsActivity)
            entry.showWhenActive = true
            XCTAssertEqual(MenuPolicy.desired(entry,expanded:false,suppressed:[]),.active)
            XCTAssertEqual(MenuPolicy.desired(entry,expanded:true,suppressed:[]),.on)
            XCTAssertEqual(MenuPolicy.encode(.on,key:key,base:.bits(n)),.bits(n+16))
            XCTAssertEqual(MenuPolicy.encode(.active,key:key,base:.bits(n+16)),.bits(n))
            let doc = LayoutDocument(entries:[entry])
            for group in [ItemGroup.visible,.alwaysHidden] {
                let next = try LayoutEditor.setVisibility(group == .visible ? .visible : .alwaysHidden, for: id, in: doc)
                XCTAssertFalse(next.entries[0].showWhenActive)
                for expanded in [false,true] {
                    XCTAssertEqual(MenuPolicy.desired(next.entries[0],expanded:expanded,suppressed:[]),group == .visible ? .on : .off)
                }
                XCTAssertEqual(try LayoutEditor.reorder(id, at: 0, in: next), next)
            }
        }
    }
}
