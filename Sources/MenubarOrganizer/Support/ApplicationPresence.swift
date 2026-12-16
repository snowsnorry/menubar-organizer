import AppKit
import OrganizerCore

/// Require a second lookup after a polling interval. Updates can temporarily
/// remove the bundle, and a hidden or quit app can have no observed icons.
struct ApplicationPresence {
    private var missingSince: [String: TimeInterval] = [:]

    @MainActor
    static func installedURL(for id: String) -> URL? {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).first { url in
            let path = url.standardizedFileURL.pathComponents
            return !path.contains(".Trash") && !path.contains(".Trashes") &&
                FileManager.default.fileExists(atPath: url.path)
        }
    }

    mutating func removeUninstalled(from layout: inout LayoutDocument,
                                   active: Set<String>, now: TimeInterval,
                                   installed: (String) -> Bool) {
        // A helper can be the only running part of an app, or have no separate
        // Launch Services registration. Check the owner and all its icons together.
        var bundles = [String: Set<String>]()
        for entry in layout.entries {
            guard let key = entry.policyKey, key.hasPrefix("app:") else { continue }
            bundles[key, default: []].insert(entry.ownerID ?? entry.bundleID)
            bundles[key, default: []].insert(entry.bundleID)
        }
        var pending = [String: TimeInterval]()
        var removed = Set<String>()
        for (key, ids) in bundles {
            guard ids.isDisjoint(with: active), !ids.contains(where: installed) else { continue }
            let first = missingSince[key] ?? now
            if now - first >= 5 { removed.insert(key) }
            else { pending[key] = first }
        }
        missingSince = pending
        layout.entries.removeAll { $0.policyKey.map(removed.contains) == true }
    }
}
