import Foundation

/// A pending record is durable before dispatch. A crash can leave either side of the write.
public struct RecoveryRecord: Codable, Sendable, Equatable {
    public let base: Preference
    public var previous: Preference?
    public var expected: Preference
    public init(base: Preference, previous: Preference?, expected: Preference) {
        self.base = base
        self.previous = previous
        self.expected = expected
    }
    public func owns(_ current: Preference) -> Bool { current == expected || current == previous }
}

public struct RecoveryJournal: Codable, Equatable, Sendable {
    public var version = 1
    public var session = UUID()
    public var records = [String: RecoveryRecord]()
    public var external = Preferences()
    public init() {}

    public mutating func prepare(_ changes: Preferences, current: Preferences) throws {
        for (key, target) in changes {
            guard let before = current[key], records[key]?.owns(before) != false else {
                throw LayoutValidationError.invalidIdentity
            }
            records[key] = RecoveryRecord(base: records[key]?.base ?? before, previous: before, expected: target)
        }
    }

    public mutating func reconcile(_ current: Preferences) {
        for (key, record) in records {
            guard let now = current[key] else { continue }
            if !record.owns(now) {
                // Only visibility changes are imported into the layout.
                if !key.hasPrefix("position:"), !key.hasPrefix("appBinding:") { external[key] = now }
                records[key] = nil
            } else if now == record.base {
                records[key] = nil
            } else {
                records[key]?.previous = nil
                records[key]?.expected = now
            }
        }
    }

    public func restoration(_ current: Preferences) -> Preferences {
        var values = Preferences()
        for (key, record) in records {
            if let value = current[key], record.owns(value), record.base != value { values[key] = record.base }
        }
        return values
    }
}
