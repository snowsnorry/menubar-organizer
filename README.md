# Menubar Organizer 2.0

A native SwiftPM menu bar utility for macOS 27. The settings window is available in English and Russian. The deployment target is macOS 27.0 and tested systems include macOS 27.3 (26C62) and 27.3.1 (26C91). Build with Xcode 27 and Command Line Tools.

## Behavior

Settings shows a single list in left-to-right menu bar order. Drag a row or select it and press Option-Up or Option-Down to move it. Revealing and collapsing filter this order. A visibility change keeps the row in place, including icons that are always hidden. Click the eye at the right of a row to choose a rule.

- **Always show** keeps the icon visible.
- **Show when expanded** reveals it when you click … or use Command-Shift-H in the app.
- **Show when expanded or active** also lets macOS show Focus, Displays, Screen Mirroring or Sound during activity. The blue bolt identifies this rule.
- **Always hide** keeps the icon hidden even while expanded.

A gray eye with a lock indicates that visibility cannot be changed. The Organizer button is always visible and can still be moved in the list or by Command-dragging it in the menu bar. Icons belonging to the same application share a visibility rule. Click OK to save and apply changes. Cancel or close the window to discard the draft.

The inactivity timer defaults to five seconds, ranges from 1 to 60 seconds, restarts on pointer movement in the menu bar and pauses for open menus. Some menus do not signal dismissal until the next outside click.

At first import, items disabled in System Settings enter Always hide. During a session, disabling an item in macOS moves it to Show when expanded and keeps it hidden until the next reveal. Enabling it moves it to Always show. Choosing conditional display enables Show when expanded or active. Verified manual reorders update the observed slots in the unified list. Closed applications keep their settings. When an application and its helpers are no longer running or installed, Organizer removes their rows from the saved layout after a second check at least five seconds later. Reinstalled applications are imported using the current macOS settings.

## Permissions and limits

Enable Accessibility in System Settings. Use **Allow app icons…** and **Allow ordering…** to select the indicated files in the standard Open dialog. These grants are separate. Missing access limits the affected features. Check that the same signing identity is used after rebuilding. Close competing menu bar managers before applying changes.

The app changes actual macOS display preferences and preferred position weights. It uses no Assessment Mode. The underlying formats are private and can change. Ten Control Center modules and Input Sources use preference domains. Siri, VPN and Time Machine use private Control Center interfaces. At launch, the app and recovery helper each test the available getters in a separate read-only process. Compatible macOS updates need no build list changes. Each icon requires a matching getter and setter and an independent settings check against SystemUIServer or Siri. If the probe fails, these controls stay locked. If a single setting disagrees, that icon stays locked while the mismatch persists. The Siri row controls only its menu bar icon. It supports Always show, Show when expanded and Always hide. Weather can be reordered when its unique live position is available, while macOS controls its visibility. Live Activities (including the Accessibility indicator) are omitted from the settings list and left untouched in the menu bar. Spotlight, privacy indicators, ambiguous owners and unknown values are left unmanaged. Clock and Control Center are pinned. Inaccessible positions or an unverified order can defer ordering.

When a development build moves from a build folder to Applications, macOS can keep the icon tied to the old executable. If the registration contains only that path and Organizer identifies a single running owner with the same app and executable names, it temporarily adds the bundle ID to the registration. The original path stays in place. On exit, Organizer restores visibility before removing its temporary association.

After a transient menu bar scan failure, the app retries automatically. A successful scan clears the inventory warning. If it persists, click Refresh. Console logs the scan error under subsystem `local.menubarorganizer.app`, category `inventory`.

## Recovery

The app stores its layout and a private recovery journal in `~/Library/Application Support/MenubarOrganizer`. Version 1 and 2 layouts are backed up before migration to file format 3. The previous expanded order is preserved and always-hidden items follow it. Settings disabled in macOS take priority when importing version 1. An unavailable domain is imported when access is granted.

Each session captures a fresh baseline. On exit, Organizer restores the fields it changed, preserving detected external changes. A second process of the same signed executable monitors the owner through private pipes. It can replay the journal if the owner dies. If both processes stop, relaunch the app to recover. If recovery is incomplete, regrant missing file access, refresh, then quit normally. Keep the journal until recovery is complete. There is no atomic compare-and-swap for the shared macOS preference blocks, and an external write identical to an expected value cannot be distinguished reliably.

## Build and verification

```sh
swift test --disable-sandbox
./script/build_and_run.sh --app-build
open -n dist/MenubarOrganizer.app --args --preview
```

The preview uses sample data. To install and run a signed build, set `SIGN_IDENTITY` to the existing developer signing identity and run `./script/build_and_run.sh --app`. The installer verifies the bundle identifier and signing team and waits for the previous processes to exit. If the recovery journal remains, finish recovery before replacing the bundle.

The [migration plan and manual acceptance matrix](docs/assessment-free-migration.md) describe the design and remaining live checks. Unit tests use isolated files and fixtures. They do not establish support for all macOS builds, display configurations or active system services.
