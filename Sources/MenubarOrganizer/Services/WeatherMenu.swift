import AppKit
import OrganizerCore

/// Only the menu bar login item. The system switch remains under macOS control.
@MainActor
enum WeatherMenu {
    static let url = URL(fileURLWithPath:
        "/System/Applications/Weather.app/Contents/Library/LoginItems/WeatherMenu.app", isDirectory: true)

    static func state(setting: NSNumber?, running: Bool) throws -> Preference {
        guard let setting, CFGetTypeID(setting) != CFBooleanGetTypeID() else {
            throw PreferenceError.unreadable
        }
        switch setting.doubleValue {
        case 2: return .flag(running)
        case 8: return .absent
        default: throw PreferenceError.incompatible
        }
    }

    static func process() throws -> NSRunningApplication? {
        guard Bundle(url: url)?.bundleIdentifier == ItemRegistry.weatherBundleID else {
            throw PreferenceError.unavailable
        }
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: ItemRegistry.weatherBundleID)
            .filter { !$0.isTerminated }
        guard matches.count <= 1, matches.allSatisfy({
            $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        }) else { throw PreferenceError.incompatible }
        return matches.first
    }

    static func setRunning(_ running: Bool) async throws {
        let app = try process()
        if running {
            guard app == nil else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else if let app {
            guard app.terminate() else { throw PreferenceError.unavailable }
        }
    }
}
