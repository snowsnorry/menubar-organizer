import Foundation

public enum DisplayMode: Sendable { case off, active, on }

/// Exact raw values are retained separately from the semantic display mode.
public enum Preference: Codable, Equatable, Sendable {
    case absent, flag(Bool), bits(Int), weight(Double)
    case appBinding(executable: String, includesBundle: Bool)
}

public typealias Preferences = [String: Preference]

public enum MenuPolicy {
    public static let conditional: Set<String> = ["FocusModes", "Display", "ScreenMirroring", "Sound"]
    public static let modules = ["WiFi", "Bluetooth", "Battery", "AirDrop", "KeyboardBrightness",
                                 "UserSwitcher", "FocusModes", "Display", "ScreenMirroring", "Sound"]
    public static let system: [String: (key: String, bundle: String)] = {
        var result = [String: (String, String)]()
        for key in modules {
            result["system-position:module:" + (key == "Display" ? "Displays" : key)] = (key,"com.apple.MenuBarAgent")
        }
        result[ItemRegistry.vpnPositionID] = ("VPN","com.apple.systemuiserver")
        result[ItemRegistry.timeMachinePositionID] = ("TimeMachine","com.apple.systemuiserver")
        result[ItemRegistry.siriPositionID] = ("Siri","com.apple.systemuiserver")
        result["system-position:status:com.apple.TextInputMenuAgent::Item-0"] = ("Input","com.apple.TextInputMenuAgent")
        return result
    }()

    public static func mode(_ key: String, _ value: Preference) -> DisplayMode? {
        switch value {
        case .absent: return key == "WiFi" ? .on : nil
        case .flag(let b): return b ? .on : .off
        case .weight, .appBinding: return nil
        case .bits(let n):
            let allowed: [Int]
            switch key {
            case "WiFi": allowed = [2,8,18,24]
            case "Bluetooth","Battery","UserSwitcher": allowed = [18,24]
            case "AirDrop": allowed = [2,8]
            case "KeyboardBrightness": allowed = [3,9]
            case "FocusModes","Display","ScreenMirroring","Sound": allowed = [0,2,8,16,18,24]
            default: return nil
            }
            guard allowed.contains(n) else { return nil }
            if n & 8 != 0 { return .off }
            return conditional.contains(key) && n & 16 == 0 ? .active : .on
        }
    }

    public static func encode(_ mode: DisplayMode, key: String, base: Preference) -> Preference? {
        guard let original = self.mode(key, base), mode != .active || conditional.contains(key) else { return nil }
        if original == mode { return base }
        switch base {
        case .flag: return .flag(mode == .on)
        case .absent: return .bits(8)
        case .weight, .appBinding: return nil
        case .bits(let bits):
            if mode == .off { return .bits(bits & ~2 | 8) }
            var value = bits & ~8
            if original == .off && !["Sound","ScreenMirroring"].contains(key) { value |= 2 }
            if conditional.contains(key) { value = mode == .active ? value & ~16 : value | 16 }
            let candidate = Preference.bits(value)
            return self.mode(key, candidate) == mode ? candidate : nil
        }
    }

    public static func assign(_ mode: DisplayMode, to entry: inout LayoutEntry, importing: Bool) {
        if importing && entry.group == .hidden && mode != .off {
            entry.showWhenActive = false
        } else {
            entry.group = mode == .on ? .visible : mode == .off && importing ? .alwaysHidden : .hidden
            entry.showWhenActive = mode == .active
        }
        entry.pendingImport = nil
    }

    public static func desired(_ entry: LayoutEntry, expanded: Bool, suppressed: Set<String>) -> DisplayMode {
        switch entry.group {
        case .visible: return .on
        case .alwaysHidden: return .off
        case .hidden:
            if expanded && !suppressed.contains(entry.policyKey ?? "") { return .on }
            return entry.showWhenActive ? .active : .off
        }
    }

    public static func order(_ layout: LayoutDocument) -> [String] {
        // Filter a single sequence. The current system inventory decides
        // which conditional and temporarily revealed items occupy a slot.
        layout.entries.compactMap { entry in
            guard entry.group != .alwaysHidden else { return nil }
            guard entry.policyKey != nil || entry.bundleID == ItemRegistry.organizerBundleID ||
                    ItemRegistry.positionOnlyKey(for: entry) != nil else { return nil }
            return entry.id
        }
    }
}
