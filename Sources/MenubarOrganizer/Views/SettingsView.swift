import AppKit
import SwiftUI
import OrganizerCore

struct SettingsView: View {
    let model: SettingsModel
    @State private var selection: String?
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var dragOrigin: CGFloat?
    @State private var insertion: (id: String, below: Bool)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let failure = model.failureMessage {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color.red.opacity(0.08))
                    .accessibilityIdentifier("settings.failure")
                Divider()
            }
            if !model.accessibilityGranted {
                permissionBanner
                Divider()
            }
            itemList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 500, minHeight: 420)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text("settings.title"))
                    .font(.system(size: 21, weight: .semibold))
                Text(L10n.text("settings.subtitle"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let status = model.statusMessage, !status.isEmpty, status != model.failureMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.status")
                }
            }
            Spacer(minLength: 0)
            if model.needsApplications {
                Button(L10n.text("applicationsAccess.button")) { Task { await model.grantAccess(applications:true) } }
                    .disabled(model.isBusy)
            }
            if model.needsPositions {
                Button(L10n.text("positionAccess.button")) { Task { await model.grantAccess(applications:false) } }
                    .disabled(model.isBusy)
            }
            if model.isBusy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(L10n.text("status.applying"))
            }
            Button {
                Task { await model.refresh(retryPendingRestore: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help(L10n.text("action.refresh"))
            .accessibilityLabel(L10n.text("action.refresh"))
            .disabled(model.isBusy || model.isPreview)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.text("permission.explanation"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(L10n.text("permission.open")) { model.requestAccessibility() }
        }
        .padding(16)
    }

    private var itemList: some View {
        Group {
            if model.displayedItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.accessibilityGranted ? "menubar.rectangle" : "lock")
                        .font(.system(size: 28)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(L10n.text(model.accessibilityGranted ? "empty.title" : "permission.title"))
                        .font(.headline)
                    Text(L10n.text(model.accessibilityGranted ? "empty.description" : "permission.description"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 310)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(model.displayedItems) { item in
                        SettingsItemRow(item: item, icon: model.icon(for: item),
                                        enabled: !model.isBusy && model.accessibilityGranted,
                                        drag: { updateDrag(item.id, offset: $0) }) { choice in
                            model.setVisibility(choice, for: item.id)
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            rowFrames[item.id] = frame
                        }
                        .onDisappear { rowFrames[item.id] = nil }
                        .overlay(alignment: insertion?.below == true ? .bottom : .top) {
                            if insertion?.id == item.id {
                                Rectangle().fill(Color.accentColor).frame(height: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .tag(item.id)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowSeparator(.visible)
                        .moveDisabled(model.isBusy || !model.accessibilityGranted || !item.canReorder)
                    }
                    .onMove { offsets, destination in
                        model.reorder(from: offsets, to: destination)
                    }
                }
                .listStyle(.inset)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard press.modifiers.contains(.option), let selection,
                          let index = model.displayedItems.firstIndex(where: { $0.id == selection }) else {
                        return .ignored
                    }
                    let destination = press.key == .upArrow ? index - 1 : index + 2
                    model.reorder(from: [index], to: destination)
                    return .handled
                }
                .accessibilityLabel(L10n.text("list.label"))
            }
        }
    }

    // The grip uses the measured row frames for direct dragging. A drop
    // elsewhere on the row uses the List's native move handler.
    private func updateDrag(_ id: String, offset: CGFloat?) {
        if let offset {
            guard let origin = dragOrigin ?? rowFrames[id]?.midY else { return }
            dragOrigin = origin
            let y = origin + offset
            guard let nearest = rowFrames.min(by: { abs($0.value.midY - y) < abs($1.value.midY - y) }) else { return }
            if model.displayedItems.first(where: { $0.id == nearest.key })?.isPinnedSystemItem == true,
               let firstFixed = model.displayedItems.first(where: \.isPinnedSystemItem) {
                insertion = (firstFixed.id, false)
            } else {
                insertion = (nearest.key, y >= nearest.value.midY)
            }
            return
        }
        defer { insertion = nil; dragOrigin = nil }
        let rows = model.displayedItems
        guard let insertion, let source = rows.firstIndex(where: { $0.id == id }),
              let target = rows.firstIndex(where: { $0.id == insertion.id }) else { return }
        selection = id
        model.reorder(from: [source], to: target + (insertion.below ? 1 : 0))
    }

    private var footer: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                Stepper(value: Binding(get: { model.hideDelay }, set: { model.setHideDelay($0) }),
                        in: 1...60, step: 1) {
                    HStack(spacing: 6) {
                        Text(L10n.text("settings.hideAfter"))
                        Text(L10n.format("duration.seconds", Int(model.hideDelay)))
                            .monospacedDigit()
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
                .fixedSize()
                Spacer()
                Toggle(L10n.text("settings.launchAtLogin"), isOn: Binding(
                    get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .fixedSize()
            }
            HStack(spacing: 10) {
                if model.hasChanges {
                    Text(L10n.text("status.unsaved")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("action.cancel")) { model.cancelSettings() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("action.ok")) {
                    Task { _ = await model.confirmSettings() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(model.isBusy)
        .font(.callout)
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }
}
