import Foundation

enum OperationFailureMessage {
    static func key(for error: String?) -> String? {
        switch error {
        case "runtimeUnavailable": "status.runtimeIncompatible"
        case "competingManager": "status.competingManager"
        case "activationTimedOut": "status.activationTimedOut"
        case "allocationFailed": "status.allocationFailed"
        case "permissionDenied": "status.accessibilityRequired"
        case "staleGeometry", "timeBudgetExceeded", "inventoryLimitExceeded", "ambiguousIdentity":
            "status.inventoryUnavailable"
        case let value? where value.hasPrefix("activationFailed("): "status.activationFailed"
        case let value? where value.hasPrefix("targetNotRunning("): "status.targetNotRunning"
        case let value? where value.hasPrefix("invalidTarget("): "status.invalidTarget"
        default: nil
        }
    }
}
