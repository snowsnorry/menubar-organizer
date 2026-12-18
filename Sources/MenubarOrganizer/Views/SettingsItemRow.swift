import AppKit
import SwiftUI
import OrganizerCore

struct SettingsItemRow: View {
    let item: RegistryItem
    let icon: NSImage?
    let enabled: Bool
    let drag: (CGFloat?) -> Void
    let choose: @MainActor @Sendable (ItemVisibility) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private func image(_ choice: ItemVisibility) -> Image {
        Image(nsImage: VisibilityIcon.image(choice, dark: colorScheme == .dark))
    }

    private func title(_ choice: ItemVisibility) -> String {
        L10n.text("group.\(choice.rawValue)")
    }

    private var lockReason: String {
        if item.entry.bundleID == ItemRegistry.organizerBundleID { return L10n.text("row.organizer") }
        if item.availability == .ambiguous { return L10n.text("availability.ambiguous") }
        if item.isPinnedSystemItem { return L10n.text("row.pinned") }
        if item.canReorder { return L10n.text("row.positionOnly") }
        return L10n.text("row.unsupported")
    }

    private var hint: String {
        if item.linkedIconCount > 1 { return L10n.text("row.linked") }
        if item.id == ItemRegistry.timeMachinePositionID { return L10n.text("row.timeMachine") }
        if item.id == ItemRegistry.weatherPositionID && item.canSetVisibility { return L10n.text("row.weather") }
        if item.availability == .absent { return L10n.text("availability.absent") }
        return item.displayName
    }

    var body: some View {
        HStack(spacing: 8) {
            ReorderGrip(drag: drag)
                .frame(width: 22, height: 30)
                .opacity(item.canReorder ? 1 : 0)
                .allowsHitTesting(enabled && item.canReorder)
                .accessibilityHidden(true)
            ApplicationIcon(image: icon, size: 24).padding(.trailing, 4)
            Text(item.displayName)
                .font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(hint)
            Spacer(minLength: 4)
            if item.canSetVisibility {
                visibilityMenu
            } else {
                Image(nsImage: VisibilityIcon.locked)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 30)
                    .help(lockReason)
                    .accessibilityLabel(lockReason)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var visibilityMenu: some View {
        Menu {
            Picker(L10n.text("row.visibility"), selection: Binding(
                get: { item.entry.visibility }, set: choose
            )) {
                ForEach(item.visibilityChoices, id: \.self) { choice in
                    Label { Text(title(choice)) } icon: { image(choice) }.tag(choice)
                }
            }
            .labelsHidden()
            .pickerStyle(.inline)
        } label: {
            image(item.entry.visibility)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(width: 34, height: 30)
        .background(.primary.opacity(hovering && enabled ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .disabled(!enabled)
        .help(title(item.entry.visibility))
        .accessibilityIdentifier("visibility.\(item.id)")
        .accessibilityLabel("\(item.displayName), \(L10n.text("row.visibility"))")
        .accessibilityValue(title(item.entry.visibility))
    }
}

struct ApplicationIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Keep tracking the grip when the pointer leaves the source row. The list
/// can otherwise start a second drag and cancel the original gesture.
private struct ReorderGrip: NSViewRepresentable {
    let drag: (CGFloat?) -> Void

    final class Grip: NSButton {
        var drag: ((CGFloat?) -> Void)?

        override func mouseDown(with event: NSEvent) {
            guard let window, let drag else { return }
            let start = event.locationInWindow.y
            let center = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil).y
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let y = next.locationInWindow.y
                if abs(y - start) > 3 { moved = true }
                if moved {
                    if next.type == .leftMouseDragged { _ = autoscroll(with: next) }
                    drag(center - y)
                }
                if next.type == .leftMouseUp { break }
            }
            drag(nil)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    func makeNSView(context: Context) -> Grip {
        let grip = Grip()
        grip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        grip.imagePosition = .imageOnly
        grip.isBordered = false
        grip.contentTintColor = .tertiaryLabelColor
        grip.focusRingType = .none
        grip.toolTip = L10n.text("row.move")
        return grip
    }

    func updateNSView(_ grip: Grip, context: Context) { grip.drag = drag }
}
