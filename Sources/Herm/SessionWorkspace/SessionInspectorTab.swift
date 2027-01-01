import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SessionInspectorTabItem: Identifiable {
    let id: String
    let title: String
    let icon: Ph
    let isSelected: Bool
    let select: () -> Void
    var close: (() -> Void)?
    var pinned = false
    var togglePin: (() -> Void)?
    var bulkActions: [TabCloseRange: () -> Void] = [:]
    /// Set for a group chat tab, whose members' avatars replace the icon.
    var groupRoomID: String?
    /// The Hermes profile a session tab belongs to; its bot's avatar replaces the icon.
    var profileID: String?
    var gatewayID: String?
    var sessionID: String?
    /// Set for a tab that shows one file; a known file type replaces `icon` with its type icon.
    var fileName: String?
    var pluginCodicon: String?
    /// The roster holding `profileID`'s bot, on the gateway the tab's chat belongs to.
    var bots: BotModeModel?
    var miniature: InspectorMiniature?
    var safeTitle: String?
    var timelineModel: DockModel?
}

/// Subscribe only while the preview is on screen, not for every tab in the strip.
struct InspectorTabPreview: View {
    let tab: SessionInspectorTabItem
    @State private var turns: [Bool] = []

    var body: some View {
        if let model = tab.timelineModel {
            InspectorMiniatureView(value: .timeline(turns))
                .onReceive(
                    model.$messages.map { messages in
                        messages.suffix(8).map { $0.role == .user }
                    }.removeDuplicates()
                ) { turns = $0 }
        } else {
            InspectorMiniatureView(value: tab.miniature ?? .concealed)
        }
    }
}

/// The avatar of the bot a chat tab belongs to; the tab's glyph until its roster has that bot.
private struct SessionInspectorTabBotIcon<Fallback: View>: View {
    @ObservedObject var bots: BotModeModel
    let profileID: String?
    @ViewBuilder let fallback: Fallback

    var body: some View {
        if let bot = SidebarAgentGrouping.ownerBot(
            profileID: profileID, scopeProfileID: bots.selectedProfileID, bots: bots.bots.filter { !$0.isHidden })
        {
            // Matches split tabs' 16pt avatar inside the 12pt icon slot the strip's widths assume.
            BotAvatarView(bot: bot, imageData: bots.avatarImages[bot.id], size: 16, animated: false)
                .dockPadding(.horizontal, -2)
                .accessibilityHidden(true)
        } else {
            fallback
        }
    }
}

struct SessionInspectorTabDrag: Codable, Transferable {
    let workspace: String
    let id: String
    static let pasteboardType = NSPasteboard.PasteboardType("io.github.chryzxc.Herm.inspector-tab")

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(
            contentType: UTType(exportedAs: pasteboardType.rawValue, conformingTo: .data))
    }
}

/// Presentation order only; previews and their order live for the current app run.
@MainActor
final class SessionInspectorTabOrder: ObservableObject {
    static let shared = SessionInspectorTabOrder()
    @Published private(set) var orders: [String: [String]] = [:]

    func ordered(_ available: [String], in workspace: String) -> [String] {
        let saved = orders[workspace] ?? []
        return saved.filter { available.contains($0) } + available.filter { !saved.contains($0) }
    }

    @discardableResult
    func move(_ drag: SessionInspectorTabDrag, to target: String, available: [String], in workspace: String) -> Bool {
        guard drag.workspace == workspace, drag.id != target else { return false }
        var ids = ordered(available, in: workspace)
        guard let sourceIndex = ids.firstIndex(of: drag.id), let targetIndex = ids.firstIndex(of: target) else {
            return false
        }
        ids.insert(ids.remove(at: sourceIndex), at: targetIndex)
        orders[workspace] = ids
        return true
    }
}

@MainActor
final class SessionInspectorTabSurface {
    weak var view: NSView?
}

struct SessionInspectorTab: View {
    let tab: SessionInspectorTabItem
    let compact: Bool
    let drag: SessionInspectorTabDrag
    let reorder: @MainActor (SessionInspectorTabDrag) -> Bool
    let moveLeft: (() -> Void)?
    let moveRight: (() -> Void)?

    @State private var hovered = false
    @State private var keyboardFocused = false
    @Environment(\.dockHostVisible) private var visible
    @State private var isDropTarget = false
    @State private var surface = SessionInspectorTabSurface()

    private var showsTitle: Bool { !compact }

    var body: some View {
        HStack(spacing: 0) {
            selectionButton
            if showsTitle, !tab.pinned, let close = tab.close {
                DockTabCloseButton(title: tab.title, compact: false, action: close)
            }
        }
        .dockWorkspaceTab(selected: tab.isSelected, hovered: hovered)
        .overlay {
            if isDropTarget {
                DockThemeShape(cornerRadius: DockLayout.controlRadius)
                    .stroke(Color.dockAccent, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .background {
            SessionInspectorTabHoverArea(surface: { surface.view = $0 }) { inside in
                hovered = inside
            }
        }
        .transaction { $0.animation = nil }
        .onDrop(
            of: [SessionInspectorTabDrag.pasteboardType.rawValue],
            delegate: SessionInspectorTabDropDelegate(isTargeted: $isDropTarget, reorder: reorder)
        )
        .dockContextMenu {
            Button("Move tab left", icon: .arrowLeft) { moveLeft?() }.disabled(moveLeft == nil)
            Button("Move tab right", icon: .arrowRight) { moveRight?() }.disabled(moveRight == nil)
            if let toggle = tab.togglePin {
                Button(tab.pinned ? "Unpin tab" : "Pin tab", icon: .pushPin, action: toggle)
            }
            ForEach(TabCloseRange.allCases, id: \.self) { range in
                if let action = tab.bulkActions[range] { Button(range.rawValue, action: action) }
            }
            if !tab.pinned, let close = tab.close {
                Divider()
                Button("Close tab", icon: .x, action: close)
            }
        }
    }

    private var selectionButton: some View {
        let concealed = tab.miniature == .concealed
        let title = concealed ? (tab.safeTitle ?? "Private tab") : tab.title
        return SessionInspectorTabDragSource(
            payload: drag, title: tab.title, isSelected: tab.isSelected, select: tab.select,
            dragging: { _ in }, entered: { hovered = true }, content: selectionLabel, preview: { surface.view },
            middleClose: tab.pinned ? nil : tab.close, focusChanged: { keyboardFocused = $0 }
        )
        .background(
            DockHoverTipAnchor(
                text: title, edge: .bottom, gap: 6, hovering: visible && (hovered || keyboardFocused),
                preview: DockHoverTipPreview(
                    contentID: AnyHashable([
                        tab.id, title, String(describing: tab.miniature), tab.profileID ?? "", tab.gatewayID ?? "",
                        String(tab.isSelected),
                    ]),
                    content: AnyView(
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                if let bots = tab.bots {
                                    SessionInspectorTabBotIcon(bots: bots, profileID: tab.profileID) {
                                        DockIcon(tab.icon)
                                    }
                                } else {
                                    DockIcon(tab.icon)
                                }
                                Text(title).dockFont(.body, weight: .semibold).lineLimit(2)
                            }
                            if tab.miniature != nil { InspectorTabPreview(tab: tab) }
                            Text(
                                [tab.profileID, tab.gatewayID, tab.isSelected ? "Active" : "Click to switch"].compactMap
                                {
                                    $0
                                }.joined(separator: " · ")
                            ).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        }.dockPadding(10).frame(maxWidth: 280, alignment: .leading)))))
    }

    private var glyph: some View {
        DesktopPluginTabIcon(
            codicon: tab.pluginCodicon, fallback: tab.icon, size: 12, weight: tab.isSelected ? .fill : .regular,
            color: tab.isSelected ? .dockPrimaryText : .dockSecondaryText)
    }

    private var selectionLabel: some View {
        HStack(spacing: 6) {
            // Known file types show their type icon; anything else keeps the generic glyph.
            if tab.pinned {
                DockIcon(.pushPin, size: 12, color: .dockAccent)
            } else if let fileName = tab.fileName, ArtifactFileIcon.mappedName(for: fileName) != nil,
                let image = ArtifactFileIcon.image(for: fileName)
            {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 12, height: 12).accessibilityHidden(true)
            } else if let bots = tab.bots {
                SessionInspectorTabBotIcon(bots: bots, profileID: tab.profileID) { glyph }
            } else {
                glyph
            }
            if showsTitle {
                Text(tab.title).lineLimit(1).frame(maxWidth: 240)
            }
        }
        .dockFont(.control, weight: tab.isSelected ? .medium : .regular)
        .dockPadding(.leading, 10)
        .dockPadding(.trailing, 6)
        .frame(height: 32)
    }
}
