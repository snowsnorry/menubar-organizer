import AppKit

/// macOS 27's private position table. File access is explicitly granted with
/// NSOpenPanel; only uniquely matched status items may be written.
@MainActor
final class PreferenceAccess {
    enum Failure: Error {
        case accessRequired, wrongFile, unreadable
    }

    let fileURL: URL
    let bookmarkKey: String
    let prefix: String
    var domain: String { fileURL.deletingPathExtension().path }
    init(applications: Bool) {
        let group = applications ? "group.com.apple.controlcenter" : "com.apple.MenuBar"
        fileURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/\(group)/Library/Preferences/\(group).plist")
        bookmarkKey = applications ? "MenuBarApplicationsBookmark" : "MenuBarPositionTableBookmark"
        prefix = applications ? "applicationsAccess" : "positionAccess"
    }
    private var grantedURL: URL?
    private var scoped = false

    func ensureAccess(promptIfNeeded: Bool = true) throws {
        if let grantedURL {
            if (try? Data(contentsOf: grantedURL)) != nil { return }
            closeAccess()
        }
        if let data = UserDefaults.standard.data(forKey: bookmarkKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
               !stale, url.standardizedFileURL == fileURL.standardizedFileURL {
                let started = url.startAccessingSecurityScopedResource()
                if started, (try? Data(contentsOf: url)) != nil {
                    grantedURL = url; scoped = true
                    return
                }
                if started { url.stopAccessingSecurityScopedResource() }
            }
        }
        // A prior open-panel grant may still be valid even when this
        // unsandboxed development build cannot restore its scoped bookmark.
        if (try? Data(contentsOf: fileURL)) != nil {
            grantedURL = fileURL
            scoped = false
            return
        }
        guard promptIfNeeded else { throw Failure.accessRequired }
        let panel = NSOpenPanel()
        panel.title = L10n.text(prefix + ".title")
        panel.message = L10n.text(prefix + ".message")
        panel.prompt = L10n.text("positionAccess.choose")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = fileURL.deletingLastPathComponent()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { throw Failure.accessRequired }
        guard url.standardizedFileURL == fileURL.standardizedFileURL else { throw Failure.wrongFile }
        let started = url.startAccessingSecurityScopedResource()
        guard (try? Data(contentsOf: url)) != nil else {
            if started { url.stopAccessingSecurityScopedResource() }
            throw Failure.unreadable
        }
        grantedURL = url
        scoped = started
        if let bookmark = try? url.bookmarkData(options: [.withSecurityScope]) {
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        }
    }

    func closeAccess() {
        if scoped { grantedURL?.stopAccessingSecurityScopedResource() }
        grantedURL = nil
        scoped = false
    }

}
