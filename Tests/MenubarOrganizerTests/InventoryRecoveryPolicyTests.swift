import XCTest
@testable import MenubarOrganizer

@MainActor
final class InventoryRecoveryPolicyTests: XCTestCase {
    private enum Failure: Error { case expired, staleGeometry, permissionDenied }

    func testAppQuitAndLaunchDuringReadRecoverWithFreshInventory() async throws {
        var reads = 0
        let items = try await InventoryRecoveryPolicy.read(retryDelay: .zero) {
            reads += 1
            if reads == 1 { throw Failure.expired } // app quit during scan
            if reads == 2 { throw Failure.staleGeometry } // replacement icon arrived
            return ["remaining-app", "newly-launched-app"]
        }
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(items, ["remaining-app", "newly-launched-app"])
    }

    func testPersistentFailureStopsAfterBoundedRetries() async {
        var reads = 0
        do {
            _ = try await InventoryRecoveryPolicy.read(retryDelay: .zero) {
                reads += 1
                throw Failure.expired
            }
            XCTFail("Expected persistent failure")
        } catch { XCTAssertEqual(String(describing: error), "expired") }
        XCTAssertEqual(reads, 3)
    }

    func testPermissionFailureIsNotRetried() async {
        var reads = 0
        do {
            _ = try await InventoryRecoveryPolicy.read(retryDelay: .zero) {
                reads += 1
                throw Failure.permissionDenied
            }
            XCTFail("Expected permission failure")
        } catch { XCTAssertEqual(String(describing: error), "permissionDenied") }
        XCTAssertEqual(reads, 1)
    }

    func testCancellationStopsRecovery() async {
        let task = Task {
            try await InventoryRecoveryPolicy.read(retryDelay: .seconds(30)) {
                throw Failure.expired
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testClosedTargetIsTransientButSystemRejectionIsNot() {
        XCTAssertTrue(InventoryRecoveryPolicy.isTransient("targetNotRunning(app)"))
        XCTAssertFalse(InventoryRecoveryPolicy.isTransient("activationFailed(rejected)"))
        XCTAssertFalse(InventoryRecoveryPolicy.isTransient("runtimeUnavailable"))
    }
}
