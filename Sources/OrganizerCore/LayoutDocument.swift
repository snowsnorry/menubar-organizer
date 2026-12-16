import Foundation

public enum ItemGroup: String, Codable, Sendable, CaseIterable {
    case visible, hidden, alwaysHidden
}

/// The menu edits the reveal rule and conditional flag as one choice.
public enum ItemVisibility: String, CaseIterable, Sendable {
    case visible, hidden, activity, alwaysHidden
}

/// Persistent identity never contains a PID, display, rectangle or icon pixels.
public struct LayoutEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var bundleID: String
    public var name: String
    public var group: ItemGroup
    public var ownerID: String?
    public var showWhenActive = false
    public var pendingImport: Bool?
    public var policyKey: String? {
        if bundleID.hasPrefix("com.apple.") { return ItemRegistry.systemVisibilityTarget(for: self) }
        let owner = ownerID ?? bundleID
        guard !owner.hasPrefix("com.apple."), owner != ItemRegistry.organizerBundleID,
              bundleID != ItemRegistry.organizerBundleID else { return nil }
        return "app:" + owner
    }
    public var supportsActivity: Bool { MenuPolicy.conditional.contains(policyKey ?? "") }

    public var visibility: ItemVisibility {
        switch group {
        case .visible: .visible
        case .hidden: showWhenActive ? .activity : .hidden
        case .alwaysHidden: .alwaysHidden
        }
    }

    private enum CodingKeys: String, CodingKey { case id, bundleID, name, group, ownerID, showWhenActive, pendingImport }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decode(ItemGroup.self, forKey: .group)
        ownerID = try c.decodeIfPresent(String.self, forKey: .ownerID)
        showWhenActive = try c.decodeIfPresent(Bool.self, forKey: .showWhenActive) ?? false
        pendingImport = try c.decodeIfPresent(Bool.self, forKey: .pendingImport)
    }

    public init(id: String, bundleID: String, name: String, group: ItemGroup = .visible) {
        self.id = id; self.bundleID = bundleID; self.name = name; self.group = group
    }
}

public enum LayoutValidationError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case invalidIdentity
    case duplicateIdentity
    case inconsistentApplicationVisibility
    case invalidDelay
}

/// Array order is the requested left-to-right order across all visibility modes.
/// Third-party visibility belongs to the whole application. System position
/// identities can have independent visibility choices.
public struct LayoutDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 3
    public var version: Int
    public var entries: [LayoutEntry]
    public var hideDelay: Double
    public var launchAtLogin: Bool

    public init(version: Int = currentVersion, entries: [LayoutEntry] = [],
                hideDelay: Double = 5, launchAtLogin: Bool = false) {
        self.version = version; self.entries = entries
        self.hideDelay = hideDelay; self.launchAtLogin = launchAtLogin
    }

    public func validated() throws -> LayoutDocument {
        guard version == Self.currentVersion else { throw LayoutValidationError.unsupportedVersion(version) }
        guard hideDelay.isFinite, (1...60).contains(hideDelay) else { throw LayoutValidationError.invalidDelay }
        var identities = Set<String>()
        var visibility: [String: ItemGroup] = [:]
        for entry in entries {
            guard !entry.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LayoutValidationError.invalidIdentity
            }
            guard identities.insert(entry.id).inserted else { throw LayoutValidationError.duplicateIdentity }
            guard !entry.showWhenActive || (entry.group == .hidden && entry.supportsActivity) else {
                throw LayoutValidationError.invalidIdentity
            }
            if !(entry.bundleID.hasPrefix("com.apple.") && entry.id.hasPrefix("system-position:")) {
                if let group = visibility[entry.ownerID ?? entry.bundleID], group != entry.group {
                    throw LayoutValidationError.inconsistentApplicationVisibility
                }
                visibility[entry.ownerID ?? entry.bundleID] = entry.group
            }
        }
        return self
    }

    public func entries(in group: ItemGroup) -> [LayoutEntry] { entries.filter { $0.group == group } }
}
