import Foundation

enum InventoryRecoveryPolicy {
    static func isTransient(_ error: String) -> Bool {
        ["expired", "staleGeometry", "timeBudgetExceeded", "ambiguousIdentity"].contains(error)
            || error.hasPrefix("targetNotRunning(")
    }

    /// Discard obsolete evidence and read again. Never relax identity checks or
    /// release a visibility assertion to recover a changing inventory.
    @MainActor
    static func read<T>(retryDelay: Duration = .milliseconds(150),
                        operation: () async throws -> T) async throws -> T {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                guard attempt < 2, isTransient(String(describing: error)) else { throw error }
                try await Task.sleep(for: retryDelay)
            }
        }
        preconditionFailure("Every read attempt returns or throws")
    }
}
