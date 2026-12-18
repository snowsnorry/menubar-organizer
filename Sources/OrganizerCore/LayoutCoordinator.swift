import Foundation

/// Only preferences observed outside our acknowledged operations change the saved policy.
public struct LayoutCoordinator: Sendable {
    public private(set) var base = Preferences()
    public private(set) var expected = Preferences()
    public private(set) var suppressed = Set<String>()
    public private(set) var expanded = false
    public init() {}

    public mutating func setExpanded(_ value: Bool) {
        if !expanded && value { suppressed.removeAll() }
        expanded = value
    }

    public mutating func observe(_ current: Preferences, layout: inout LayoutDocument,
                                 external: Preferences = [:]) -> Set<String> {
        var changed = Set<String>()
        for (key, value) in current {
            if let previous = expected[key], previous != value || external[key] == value {
                changed.insert(key)
            } else if external[key] == value { changed.insert(key) }
            if base[key] == nil || changed.contains(key) { base[key] = value }
            expected[key] = value
        }
        for i in layout.entries.indices {
            guard let key = layout.entries[i].policyKey, let value = current[key],
                  let mode = MenuPolicy.mode(key,value) else { continue }
            // Weather's flag tracks a process. A delayed launch or exit is not
            // a user edit. Only an enabled system switch produces a flag.
            if key == "Weather" {
                if layout.entries[i].pendingImport == true {
                    MenuPolicy.assign(.on, to: &layout.entries[i], importing: true)
                }
                continue
            }
            if changed.contains(key) {
                MenuPolicy.assign(mode, to: &layout.entries[i], importing: false)
                if expanded && mode == .off { suppressed.insert(key) } else { suppressed.remove(key) }
            } else if layout.entries[i].pendingImport == true {
                MenuPolicy.assign(mode, to: &layout.entries[i], importing: true)
            }
        }
        return changed
    }

    public mutating func acknowledge(_ written: Preferences) {
        expected.merge(written) { _, latest in latest }
    }

    public func changes(for layout: LayoutDocument, current: Preferences) -> Preferences {
        var result = Preferences()
        for entry in layout.entries {
            guard let key = entry.policyKey, entry.pendingImport != true,
                  let original = base[key], let value = current[key], expected[key] == value else { continue }
            let desired = MenuPolicy.desired(entry, expanded: expanded, suppressed: suppressed)
            if let target = MenuPolicy.encode(desired, key: key, base: original), target != value {
                result[key] = target
            }
        }
        return result
    }
}
