import SwiftUI

/// Only the setting being edited is staged. The other axis always follows the workspace.
struct SettingsLayoutPreview: View {
    enum Setting {
        case density, chat

        func name(_ option: Bool) -> String {
            switch self {
            case .density: option ? "Compact" : "Default"
            case .chat: option ? "Tiles" : "List"
            }
        }
    }

    let setting: Setting
    let gridView: Bool
    let textSize: Double
    let apply: (Bool) -> Void
    @State private var draft: Bool?

    private var compact: Bool {
        DockWorkspaceScale.supportedTextSize(textSize) == DockWorkspaceScale.compactTextSize
    }

    private var applied: Bool { setting == .chat ? gridView : compact }
    private var selection: Bool { draft ?? applied }
    private var tiles: Bool { setting == .chat ? selection : gridView }
    private var previewCompact: Bool { setting == .density ? selection : compact }
    private var previewScale: CGFloat {
        CGFloat(previewCompact ? DockWorkspaceScale.compactTextSize : DockWorkspaceScale.defaultTextSize)
    }
    private var caption: String {
        "\(Setting.chat.name(tiles)) with \(Setting.density.name(previewCompact)) spacing"
    }
    private var title: String { setting == .chat ? "Default chat view" : "Workspace spacing" }

    private var detail: String {
        if setting == .density {
            return "Compact tightens margins across Herm and floating panels without shrinking text."
        }
        return tiles
            ? "Open Chats as tiles with status, requests, latest replies and inline answers."
            : "Open Chats with the session list beside the conversation."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            SettingsPreferenceRow(title: title, detail: detail) {
                DockSegmentedPicker(
                    selection: Binding(get: { selection }, set: { draft = $0 == applied ? nil : $0 }),
                    options: [(false, setting.name(false)), (true, setting.name(true))]
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preview \(title.lowercased())")
            }
            if selection != applied {
                miniature
                    .environment(\.dockWorkspaceScale, previewScale)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Chats preview")
                    .accessibilityValue(caption)
                HStack(spacing: DockSpacing.control) {
                    Text("Applied: \(setting.name(applied))")
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Apply \(setting.name(selection))") {
                        apply(selection)
                        draft = nil
                    }
                    .buttonStyle(.dockPrimary)
                    .fixedSize()
                }
            }
        }
        .onChange(of: applied) { draft = nil }
        .onDisappear { draft = nil }
    }

    // Show structure, never a private session title, message or invented activity.
    private var miniature: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DockSpacing.tight) {
                DockIcon(tiles ? .squaresFour : .chatsCircle, size: 15, color: .dockSecondaryText)
                Text("Preview: \(caption)").dockFont(.control)
            }
            .dockPadding(.bottom, DockSpacing.control)
            HStack(spacing: DockSpacing.control) {
                if tiles {
                    ForEach(0..<2) { _ in
                        transcript.dockWell(.raised, role: .pane)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Sessions").dockFont(.rowTitle)
                        ForEach(0..<3) { index in
                            HStack(spacing: DockSpacing.tight) {
                                Circle().frame(width: 8, height: 8)
                                line
                            }
                            .foregroundStyle(index == 0 ? Color.dockAccent : Color.dockSecondaryText)
                            .dockPadding(.top, DockSpacing.control)
                        }
                    }
                    .frame(maxWidth: 140)
                    .dockPadding(DockSpacing.group)
                    Divider().overlay(Color.dockBorderLight)
                    transcript
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.dockPrimaryText)
        .dockPadding(DockSpacing.group)
        .dockWell(.sunken, role: .pane)
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tiles ? "Latest reply" : "Chat").dockFont(.rowTitle)
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                line
                line.dockPadding(.trailing, DockSpacing.page)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .dockPadding(.vertical, DockSpacing.group)
            line
                .foregroundStyle(Color.dockAccent)
                .dockPadding(.leading, DockSpacing.page * 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(DockSpacing.group)
    }

    private var line: some View {
        Capsule().frame(height: 4).opacity(0.45)
    }
}
