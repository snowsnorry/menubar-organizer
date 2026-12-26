import XCTest
@testable import MenubarOrganizer

final class OperationFailureMessageTests: XCTestCase {
    func testFreshScanClearsOnlyInventoryFailures() throws {
        for error in ["staleGeometry", "timeBudgetExceeded", "inventoryLimitExceeded", "ambiguousIdentity"] {
            let key = try XCTUnwrap(OperationFailureMessage.key(for: error))
            XCTAssertEqual(OperationFailureMessage.afterSync(key, scanned: false), key)
            XCTAssertNil(OperationFailureMessage.afterSync(key, scanned: true))
        }
        for key in ["status.recovery", "status.saveFailed", "status.loginFailed", "status.accessibilityRequired"] {
            XCTAssertEqual(OperationFailureMessage.afterSync(key, scanned: true), key)
        }
    }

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
