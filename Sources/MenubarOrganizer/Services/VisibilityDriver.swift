import AppKit
import OrganizerCore
import ControlBridge

enum PreferenceError: Error { case unreadable, stale, unavailable, verification, locked, protection, incompatible }

/// Keys and records alternate in the nested binary plist. Never construct missing records.
struct ApplicationRegistry {
    typealias Row = [String: Any]
    private var rows: [Row]
    private var indices = [String:Int]()
    private(set) var owners = [String:String]()
    private(set) var executables = [String:String]()
    private(set) var flags = Preferences()

    init(_ data: Data) throws {
        guard let rows = try PropertyListSerialization.propertyList(from: data, format: nil) as? [Row],
              !rows.isEmpty, rows.count.isMultiple(of: 2) else { throw PreferenceError.unreadable }
        self.rows = rows
        func bundle(_ object: Any?) -> String? { (object as? [String:[String:String]])?["bundle"]?["_0"] }
        var relations = [String:Set<String>]()
        var paths = [String:Set<String>]()
        var seen = Set<String>()
        for index in stride(from: 1, to: rows.count, by: 2) {
            let row = rows[index]
            guard let id = bundle(row["location"]), !id.isEmpty, bundle(rows[index-1]) == id,
                  let number = row["isAllowed"] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID(),
                  let children = row["menuItemLocations"] as? [Row] else { continue }
            let key = "app:" + id
            guard seen.insert(id).inserted else { flags[key] = nil; indices[key] = nil; continue }
            let ids = [id] + children.compactMap(bundle)
            guard !ids.contains(ItemRegistry.organizerBundleID), !id.hasPrefix("com.apple.") else { continue }
            for child in ids { relations[child, default: []].insert(id) }
            for child in children {
                if let path = ((child["adhocBinary"] as? Row)?["_0"] as? [String:String])?["relative"] {
                    paths[path, default: []].insert(id)
                }
            }
            indices[key] = index
            flags[key] = .flag(number.boolValue)
        }
        // A registered application can also have been listed as another app's
        // helper. Keep that ambiguous child read-only. Its parent's unique
        // registration still has its own independent switch in System Settings.
        var denied = Set(paths.values.filter { $0.count > 1 }.flatMap { $0 })
        for (child,parents) in relations where parents.count > 1 {
            if parents.contains(child) { denied.insert(child) }
            let other = parents.subtracting([child])
            if other.count > 1 { denied.formUnion(other) }
        }
        for id in denied { flags["app:"+id] = nil; indices["app:"+id] = nil }
        owners = relations.compactMapValues { $0.count == 1 ? $0.first : nil }
        executables = paths.compactMapValues { $0.count == 1 ? $0.first : nil }
        guard !flags.isEmpty else { throw PreferenceError.unreadable }
    }

    func updating(_ changes: Preferences) throws -> Data {
        var result = rows
        for (key,value) in changes {
            guard case .flag(let enabled) = value, let index = indices[key] else { throw PreferenceError.stale }
            result[index]["isAllowed"] = enabled
        }
        return try PropertyListSerialization.data(fromPropertyList: result, format: .binary, options: 0)
    }
}

/// Swift calling convention validated only on the tested OS build.
@MainActor
private final class ExtraPreferences {
    private let shared: AnyObject
    private var methods = [String:(UnsafeMutableRawPointer, UnsafeMutableRawPointer)]()
    init?() {
        var version = [CChar](repeating: 0, count: 128)
        var count = version.count
        let prefix = "$s13ControlCenter28SystemItemMenuBarPreferencesC"
        guard sysctlbyname("kern.osversion", &version, &count, nil, 0) == 0,
              String(decoding: version.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) == "26C62",
              let lib = dlopen("/System/Library/PrivateFrameworks/ControlCenter.framework/ControlCenter", RTLD_NOW | RTLD_LOCAL),
              let access = dlsym(lib, prefix+"6sharedACvgZ") else { return nil }
        shared = unsafeBitCast(access,to:(@convention(thin)()->AnyObject).self)()
        for key in ["TimeMachine","VPN","Siri"] {
            let name = prefix + String(key.count+4) + "show" + key + "Sbv"
            if let getter = dlsym(lib,name+"g"), let setter = dlsym(lib,name+"s") {
                methods[key] = (getter,setter)
            }
        }
    }
    func read(_ key: String) -> Bool? {
        methods[key].map { getFlag($0.0, Unmanaged.passUnretained(shared).toOpaque()) }
    }
    func write(_ key: String, _ flag: Bool) throws {
        guard let pair = methods[key] else { throw PreferenceError.unavailable }
        setFlag(pair.1,flag,Unmanaged.passUnretained(shared).toOpaque())
    }
}

enum Domain: String, CaseIterable, Codable {
    case host, input, apps, vpn, timeMachine, siri, weather, positions
    static func of(_ key: String) -> Self {
        if key.hasPrefix("app:") { return .apps }
        if key.hasPrefix("position:") { return .positions }
        switch key {
        case "Input": return .input
        case "TimeMachine": return .timeMachine
        case "VPN": return .vpn
        case "Siri": return .siri
        case "Weather": return .weather
        default: return .host
        }
    }
}

@MainActor
final class SystemPreferences {
    let applications = PreferenceAccess(applications: true)
    let positions = PreferenceAccess(applications: false)
    private let extras = ExtraPreferences()
    private let user = kCFPreferencesCurrentUser
    private let machine = kCFPreferencesCurrentHost
    private let anyHost = kCFPreferencesAnyHost
    private let cc = "com.apple.controlcenter" as CFString
    private let input = "com.apple.TextInputMenu" as CFString
    private let tracked = "trackedApplications" as CFString
    private let table = "TrailingItemPreferredPositions" as CFString
    private(set) var registry: ApplicationRegistry?
    private var block: Data?
    private var weights = [String:NSNumber]()

    private func sync(_ domain: CFString, _ host: CFString) throws {
        guard CFPreferencesSynchronize(domain, user, host) else { throw PreferenceError.unreadable }
    }
    private func readValue(_ key: CFString, _ domain: CFString) throws -> Any {
        try sync(domain, anyHost)
        guard let value = CFPreferencesCopyValue(key,domain,user,anyHost) else { throw PreferenceError.unreadable }
        return value
    }
    func read(_ domain: Domain) throws -> Preferences {
        var result = Preferences()
        switch domain {
        case .apps:
            try applications.ensureAccess(promptIfNeeded: false)
            guard let data = try readValue(tracked,applications.domain as CFString) as? Data else { throw PreferenceError.unreadable }
            if data != block { registry = try ApplicationRegistry(data); block = data }
            guard let registry else { throw PreferenceError.unreadable }
            return registry.flags
        case .host:
            try sync(cc,machine)
            for key in MenuPolicy.modules {
                let raw = CFPreferencesCopyValue(key as CFString,cc,user,machine)
                if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                   n.doubleValue == Double(n.intValue) {
                    result[key] = .bits(n.intValue)
                } else if raw == nil && key == "WiFi" { result[key] = .absent }
            }
        case .input:
            if let value = try readValue("visible" as CFString,input) as? Bool { result["Input"] = .flag(value) }
        case .vpn, .timeMachine:
            let key = domain == .vpn ? "VPN" : "TimeMachine"
            guard let value = extras?.read(key) else { throw PreferenceError.unavailable }
            result[key] = .flag(value)
        case .siri:
            // The Control Center host bitfield can stay at 8 even while Siri is visible.
            guard let enabled = extras?.read("Siri") else { throw PreferenceError.unavailable }
            let siri = "com.apple.Siri" as CFString
            try sync(siri, anyHost)
            if let raw = CFPreferencesCopyValue("StatusMenuVisible" as CFString, siri, user, anyHost) {
                guard CFGetTypeID(raw) == CFBooleanGetTypeID(), (raw as? Bool) == enabled else {
                    throw PreferenceError.stale
                }
            }
            result["Siri"] = .flag(enabled)
        case .weather:
            try sync(cc,machine)
            let setting = CFPreferencesCopyValue("Weather" as CFString,cc,user,machine) as? NSNumber
            result["Weather"] = try WeatherMenu.state(setting: setting, running: WeatherMenu.process() != nil)
        case .positions:
            try positions.ensureAccess(promptIfNeeded: false)
            guard let table = try readValue(table,positions.domain as CFString) as? [String:NSNumber], !table.isEmpty else {
                throw PreferenceError.unreadable
            }
            weights = table
            for (key,weight) in table where weight.doubleValue.isFinite {
                result["position:"+key] = .weight(weight.doubleValue)
            }
        }
        return result
    }

    func snapshot() -> Preferences {
        Domain.allCases.reduce(into: Preferences()) { values, domain in
            if let part = try? read(domain) { values.merge(part) { _, latest in latest } }
        }
    }

    /// The caller has persisted the journal. Build a patch on the latest complete domain.
    func write(_ changes: Preferences, domain: Domain, matching before: Preferences) async throws {
        let fresh = try read(domain)
        guard changes.keys.allSatisfy({ Domain.of($0) == domain && fresh[$0] != nil && fresh[$0] == before[$0] }) else {
            throw PreferenceError.stale
        }
        switch domain {
        case .apps:
            guard let registry, let block else { throw PreferenceError.unavailable }
            let data = try registry.updating(changes)
            let name = applications.domain as CFString
            guard try readValue(tracked,name) as? Data == block else { throw PreferenceError.stale }
            CFPreferencesSetValue(tracked, data as CFData, name, user, anyHost)
            try sync(name,anyHost)
        case .positions:
            var updated = weights
            for (key, value) in changes {
                guard case .weight(let n) = value, n.isFinite else { throw PreferenceError.stale }
                updated[String(key.dropFirst("position:".count))] = NSNumber(value:n)
            }
            let name = positions.domain as CFString
            guard try readValue(table,name) as? [String:NSNumber] == weights else { throw PreferenceError.stale }
            CFPreferencesSetValue(table,updated as CFDictionary,name,user,anyHost)
            try sync(name,anyHost)
        case .input:
            guard case .flag(let enabled) = changes["Input"] else { throw PreferenceError.stale }
            CFPreferencesSetValue("visible" as CFString,NSNumber(value:enabled),input,user,anyHost)
            try sync(input,anyHost)
        case .host:
            var set = [String:Int](), remove = [String]()
            for (key,value) in changes {
                guard MenuPolicy.mode(key,value) != nil else { throw PreferenceError.incompatible }
                switch value {
                case .bits(let bits): set[key] = bits
                case .absent: remove.append(key)
                default: throw PreferenceError.stale
                }
            }
            CFPreferencesSetMultiple(set as CFDictionary,remove as CFArray,cc,user,machine)
            try sync(cc,machine)
        case .weather:
            guard case .flag = fresh["Weather"], case .flag(let running) = changes["Weather"] else {
                throw PreferenceError.unavailable
            }
            try await WeatherMenu.setRunning(running)
        case .timeMachine,.vpn,.siri:
            guard let extras, let (key,value) = changes.first, case .flag(let flag) = value else { throw PreferenceError.unavailable }
            try extras.write(key,flag)
        }
    }
}
