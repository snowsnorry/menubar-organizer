import Foundation

enum OperationFailureMessage {
    /// Called only after synchronization succeeds with no competing manager.
    static func afterSync(_ key: String?, scanned: Bool) -> String? {
        switch key {
        case "status.competingManager": nil
        case "status.inventoryUnavailable" where scanned: nil
        default: key
        }
    }

    static func key(for error: String?) -> String? {
        switch error {
        case "protection", "verification", "locked", "incompatible", "unreadable", "stale", "unavailable":
            "status.recovery"
        case "competingManager": "status.competingManager"
        case "permissionDenied": "status.accessibilityRequired"
        case "staleGeometry", "timeBudgetExceeded", "inventoryLimitExceeded", "ambiguousIdentity":
            "status.inventoryUnavailable"
        default: nil
        }
    }
}
