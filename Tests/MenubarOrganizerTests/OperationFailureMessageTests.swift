import XCTest
@testable import MenubarOrganizer

final class OperationFailureMessageTests: XCTestCase {
    func testBackendFailuresHaveSpecificActionableMessages() {
        for error in ["incompatible", "competingManager", "protection", "verification",
                      "locked", "permissionDenied", "staleGeometry"] {
            guard let key = OperationFailureMessage.key(for: error) else {
                XCTFail("Missing explanation for \(error)")
                continue
            }
            XCTAssertNotEqual(L10n.text(key), key, "Missing translation for \(error)")
            XCTAssertNotEqual(L10n.text(key), L10n.text("status.failed"))
        }
    }

    func testSystemErrorDetailsAreNotExposedInMessage() {
        XCTAssertEqual(OperationFailureMessage.key(for: "verification"),
                       "status.recovery")
        XCTAssertNil(OperationFailureMessage.key(for: nil))
        XCTAssertNil(OperationFailureMessage.key(for: "unrecognized"))
    }
}
