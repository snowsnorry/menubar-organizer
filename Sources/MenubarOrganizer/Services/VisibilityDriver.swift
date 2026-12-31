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
    private var registeredPaths = Set<String>()
    private(set) var flags = Preferences()
    private(set) var bindings = Preferences()

    var values: Preferences { flags.merging(bindings) { first, _ in first } }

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
        registeredPaths = Set(paths.keys)
        executables = paths.compactMapValues { $0.count == 1 ? $0.first : nil }
        guard !flags.isEmpty else { throw PreferenceError.unreadable }
        for (key,index) in indices {
            let id = String(key.dropFirst(4))
            // An unrecognized replacement invalidates our journal entry instead
            // of allowing recovery to remove a newly registered helper.
            bindings["appBinding:"+id] = Self.binding(rows[index], owner: id)
        }
    }

    private static func binding(_ row: Row, owner: String) -> Preference {
        guard let locations = row["menuItemLocations"] as? [Row],
              (1...2).contains(locations.count),
              let binary = locations.first(where: { $0["adhocBinary"] != nil }),
              let path = (binary["adhocBinary"] as? [String:[String:String]])?["_0"]?["relative"],
              (binary as NSDictionary).isEqual(to: ["adhocBinary":["_0":["relative":path]]]),
              locations.count == 1 || locations.contains(where: {
                  ($0 as NSDictionary).isEqual(to: ["bundle":["_0":owner]])
              }) else { return .absent }
        return .appBinding(executable: path, includesBundle: locations.count == 2)
    }

    /// A development build can leave only its old ad-hoc executable registered
    /// even after the signed app starts publishing the item under its bundle ID.
    func bindingForMovedApp(owner: String, executable: URL) -> Preference? {
        let suffix = executable.pathComponents.suffix(4)
        guard owners[owner] == owner,
              case .appBinding(let path, false) = bindings["appBinding:"+owner],
              executables[path] == owner, !registeredPaths.contains(executable.absoluteString),
              let old = URL(string: path), old.isFileURL, old.path != executable.path,
              executable.isFileURL, suffix == old.pathComponents.suffix(4),
              suffix.first?.hasSuffix(".app") == true, suffix.dropFirst().dropLast().elementsEqual(["Contents","MacOS"])
        else { return nil }
        return .appBinding(executable: path, includesBundle: true)
    }

    func updating(_ changes: Preferences) throws -> Data {
        var result = rows
        for (key,value) in changes {
            if key.hasPrefix("appBinding:") {
                let owner = String(key.dropFirst("appBinding:".count))
                guard case .appBinding(let path, let include) = value,
                      bindings[key] == .appBinding(executable:path, includesBundle:!include),
                      let index = indices["app:"+owner],
                      var locations = result[index]["menuItemLocations"] as? [Row] else { throw PreferenceError.stale }
                if include {
                    locations.append(["bundle":["_0":owner]])
                }
                else { locations.removeAll { $0["bundle"] != nil } }
                result[index]["menuItemLocations"] = locations
                continue
            }
            guard case .flag(let enabled) = value, let index = indices[key] else { throw PreferenceError.stale }
            result[index]["isAllowed"] = enabled
        }
        return try PropertyListSerialization.data(fromPropertyList: result, format: .binary, options: 0)
    }
}

/// Exercise the private Swift getters in a disposable process before using
/// them in either the app or its recovery helper. Never probe by writing.
@MainActor
final class ExtraPreferences {
    private let shared: AnyObject
    private var methods = [String:(UnsafeMutableRawPointer, UnsafeMutableRawPointer)]()
    private init?() {
        let prefix = "$s13ControlCenter28SystemItemMenuBarPreferencesC"
        guard let lib = dlopen("/System/Library/PrivateFrameworks/ControlCenter.framework/ControlCenter", RTLD_NOW | RTLD_LOCAL),
              let expected = NSClassFromString("ControlCenter.SystemItemMenuBarPreferences"),
              let access = dlsym(lib, prefix+"6sharedACvgZ") else { return nil }
        shared = unsafeBitCast(access,to:(@convention(thin)()->AnyObject).self)()
        guard type(of: shared) == expected else { return nil }
        for key in ["TimeMachine","VPN","Siri"] {
            let name = prefix + String(key.count+4) + "show" + key + "Sbv"
            if let getter = dlsym(lib,name+"g"), let setter = dlsym(lib,name+"s") {
                methods[key] = (getter,setter)
            }
        }
    }

    static func probe() -> Bool {
        guard let extras = ExtraPreferences(), !extras.methods.isEmpty else { return false }
        for key in extras.methods.keys {
            guard extras.read(key) != nil else { return false }
        }
        return true
    }

    static func checked() async -> ExtraPreferences? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--probe-extras"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while process.isRunning {
                guard ContinuousClock.now < deadline else { process.terminate(); return nil }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch {
            if process.isRunning { process.terminate() }
            return nil
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return ExtraPreferences()
    }

    /// Require independent evidence for each icon on every read, including
    /// the pre-write freshness check and post-write recovery verification.
    static func matches(_ key: String, enabled: Bool, setting: Any) -> Bool {
        switch key {
        case "VPN", "TimeMachine":
            guard let paths = setting as? [String] else { return false }
            let matches = paths.filter { URL(fileURLWithPath: $0).lastPathComponent == key + ".menu" }
            return matches.count == (enabled ? 1 : 0)
        case "Siri":
            guard let flag = setting as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
            return flag.boolValue == enabled
        default: return false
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
    case host, input, apps, vpn, timeMachine, siri, positions
    static func of(_ key: String) -> Self {
        if key.hasPrefix("app:") || key.hasPrefix("appBinding:") { return .apps }
        if key.hasPrefix("position:") { return .positions }
        switch key {
        case "Input": return .input
        case "TimeMachine": return .timeMachine
        case "VPN": return .vpn
        case "Siri": return .siri
        default: return .host
        }
    }
}

@MainActor
final class SystemPreferences {
    let applications = PreferenceAccess(applications: true)
    let positions = PreferenceAccess(applications: false)
    private var extras: ExtraPreferences?
    func prepareExtras() async {
        if extras == nil { extras = await ExtraPreferences.checked() }
    }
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
            return registry.values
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
        case .vpn, .timeMachine, .siri:
            let key = domain == .siri ? "Siri" : (domain == .vpn ? "VPN" : "TimeMachine")
            guard let enabled = extras?.read(key) else { throw PreferenceError.unavailable }
            let setting = try domain == .siri
                ? readValue("StatusMenuVisible" as CFString, "com.apple.Siri" as CFString)
                : readValue("menuExtras" as CFString, "com.apple.systemuiserver" as CFString)
            guard ExtraPreferences.matches(key, enabled: enabled, setting: setting) else { throw PreferenceError.stale }
            result[key] = .flag(enabled)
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
    func write(_ changes: Preferences, domain: Domain, matching before: Preferences) throws {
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
        case .timeMachine,.vpn,.siri:
            guard let extras, let (key,value) = changes.first, case .flag(let flag) = value else { throw PreferenceError.unavailable }
            try extras.write(key,flag)
        }
    }
}
