import Foundation

/// Editing state has no persistence or system effects. Only an explicit commit
/// publishes its value; cancellation always returns the last accepted document.
public struct LayoutDraft: Equatable, Sendable {
    public private(set) var committed: LayoutDocument
    public var value: LayoutDocument
    public private(set) var hasConflict = false
    public var hasChanges: Bool { value != committed }

    public init(_ document: LayoutDocument = LayoutDocument()) {
        committed = document
        value = document
    }

    public mutating func accept(_ document: LayoutDocument) {
        hasConflict = false
        committed = document
        value = document
    }

    public mutating func updateCommitted(_ document: LayoutDocument, preservingChanges: Bool) {
        guard preservingChanges && hasChanges else { accept(document); return }
        var merged = document
        if value.hideDelay != committed.hideDelay { merged.hideDelay = value.hideDelay }
        if value.launchAtLogin != committed.launchAtLogin { merged.launchAtLogin = value.launchAtLogin }
        for i in merged.entries.indices {
            let item = merged.entries[i]
            guard let edited = value.entries.first(where: { $0.id == item.id }) ??
                    value.entries.first(where: { item.policyKey != nil && $0.policyKey == item.policyKey }),
                  let original = committed.entries.first(where: { $0.id == edited.id }) else { continue }
            func differs(_ a: LayoutEntry, _ b: LayoutEntry) -> Bool {
                a.group != b.group || a.showWhenActive != b.showWhenActive
            }
            if differs(original,edited) {
                if differs(original,item) && differs(edited,item) { hasConflict = true }
                merged.entries[i].group = edited.group
                merged.entries[i].showWhenActive = edited.showWhenActive
            }
        }
        let desired = value.entries.map(\.id)
        let current = merged.entries.map(\.id)
        let shared = Set(current).intersection(desired)
        let old = committed.entries.map(\.id).filter(shared.contains)
        let local = desired.filter(shared.contains)
        let remote = current.filter(shared.contains)
        if old != local, local != remote {
            if old != remote && Set(old) == shared { hasConflict = true }
            if let ordered = try? LayoutEditor.adoptObservedOrder(local, in: merged) { merged = ordered }
        }
        committed = document
        value = merged
    }

    public mutating func cancel() { value = committed; hasConflict = false }
}
