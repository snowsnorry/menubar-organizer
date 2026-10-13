import XCTest
@testable import MenubarOrganizer

final class OperationFailureMessageTests: XCTestCase {
    func testBackendFailuresHaveSpecificActionableMessages() {
        for error in ["runtimeUnavailable", "competingManager", "activationTimedOut",
                      "allocationFailed", "permissionDenied", "staleGeometry",
                      "activationFailed(system rejected request)", "targetNotRunning(app)",
                      "invalidTarget(app)"] {
            guard let key = OperationFailureMessage.key(for: error) else {
                XCTFail("Missing explanation for \(error)")
                continue
            }
            XCTAssertNotEqual(L10n.text(key), key, "Missing translation for \(error)")
            XCTAssertNotEqual(L10n.text(key), L10n.text("status.failed"))
        }
    }

    func testSystemErrorDetailsAreNotExposedInMessage() {
        XCTAssertEqual(OperationFailureMessage.key(for: "activationFailed(private system details)"),
                       "status.activationFailed")
        XCTAssertNil(OperationFailureMessage.key(for: nil))
        XCTAssertNil(OperationFailureMessage.key(for: "unrecognized"))
    }
}
