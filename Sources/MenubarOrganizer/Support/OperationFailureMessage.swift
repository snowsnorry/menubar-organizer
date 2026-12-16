import Foundation

enum OperationFailureMessage {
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
