import AppKit
import SwiftUI

struct BotFolderRoster<Row: View>: View {
    @ObservedObject var folders: BotFolderStore
    let gatewayID: String?
    let visibleBots: [BotSummary]
    let style: DockThemePalette
    let sections: (folders: [BotFolderSection], loose: [BotChatsItem])
    @Binding var renameRequest: String?
    @ViewBuilder let row: (BotChatsItem) -> Row
    @State private var hoveredFolderID: String?
    /// The folder header (by id) or "loose" area a drag is over.
    @State private var dropTarget: String?
    /// The folder a dragged folder is hovering; it opens a gap so the dragged one lands there.
    @State private var folderGapID: String?
    /// A dragged folder is over the area below the folders, so it would land last.
    @State private var endGap = false
    /// The row that just landed in a folder, flashed once so the eye follows it.
    @State private var landedItemID: String?
    /// Per-folder drop count: each drop replays the folder's squash-and-bounce.
    @State private var folderDrops: [String: Int] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renamingFolderID: String?
    @State private var folderName = ""
    @FocusState private var isRenameFocused: Bool
    @State private var renameClickMonitor: Any?

    var body: some View {
        LazyVStack(spacing: 12) {
            ForEach(sections.folders) { section in
                folderSection(section)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
                if endGap {
                    RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                        .fill(style.selectedFill)
                        .overlay { Ph.folderSimple.image(size: 14, color: NSColor(Color.dockMetadataText)) }
                        .frame(height: 28)
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .top)))
                }
                // Unfiled rows get their own header once folders exist.
                if !sections.folders.isEmpty, !sections.loose.isEmpty {
                    sectionHeader("Other")
                }
                ForEach(sections.loose) { item in
                    itemCell(item)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                // Room to drop below the last row: back to the top level, or a folder to the end.
                Color.clear.frame(height: folders.folders.isEmpty ? 0 : 44)
            }
            .background {
                RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                    .fill(dropTarget == "loose" && !endGap ? style.selectedFill.opacity(0.4) : .clear)
            }
            .onDrop(
                of: [
                    SessionPaneDrag.pasteboardType.rawValue, BotRoomFolderDrag.pasteboardType,
                    BotFolderDrag.pasteboardType.rawValue,
                ],
                delegate: SidebarListDropDelegate(
                    isTargeted: dropBinding("loose"),
                    onItem: { item, _ in moveItem(item, to: nil) },
                    additionalItemTypes: [BotRoomFolderDrag.pasteboardType],
                    onFolder: { $0.move(in: folders, before: nil, gatewayID: gatewayID) },
                    onFolderHover: { endGap = $0 }))
        }
        .animation(reduceMotion ? nil : BotFolderMotion.spring, value: folders.folders)
        .task(id: dropTarget) { await springLoadTargetFolder() }
        .onChange(of: renameRequest, initial: true) { _, id in
            guard let id else { return }
            renameRequest = nil
            if let folder = folders.folders.first(where: { $0.id == id }) { startRename(folder) }
        }
        .onChange(of: renamingFolderID) { _, id in
            removeRenameClickMonitor()
            guard id != nil else { return }
            // A click on a non-focusable area leaves the text field focused.
            renameClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                let hit = event.window?.contentView?.hitTest(event.locationInWindow)
                if !(hit is NSTextView || hit is NSTextField) { Task { @MainActor in commitRename() } }
                return event
            }
        }
        .onDisappear { removeRenameClickMonitor() }
    }

    private func removeRenameClickMonitor() {
        if let monitor = renameClickMonitor { NSEvent.removeMonitor(monitor) }
        renameClickMonitor = nil
    }

    private func itemCell(_ item: BotChatsItem) -> some View {
        row(item)
            .background {
                if landedItemID == item.id {
                    RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                        .fill(style.selectedFill)
                        .transition(.opacity)
                }
            }
    }

    /// Flat like a Finder sidebar group: a header row aligned with the bot rows and
    /// indented children. Only a drag over it paints a fill.
    private func folderSection(_ section: BotFolderSection) -> some View {
        let folder = section.folder
        let hasGap = folderGapID == folder.id
        let isTarget = dropTarget == folder.id && !hasGap
        return LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
            folderHeader(folder, count: section.items.count)
            if !folder.isCollapsed {
                ForEach(section.items) { item in
                    itemCell(item)
                        // Lands by growing out of the header rather than sliding in.
                        .transition(
                            .asymmetric(
                                insertion: .scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity),
                                removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .topLeading))))
                }
                if section.items.isEmpty, isTarget {
                    Text("Drop to add")
                        .dockFont(.metadata)
                        .foregroundStyle(style.metadataText)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                }
            }
        }
        .background {
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                .fill(isTarget ? style.selectedFill.opacity(0.45) : .clear)
        }
        .scaleEffect(isTarget && !reduceMotion ? 1.02 : 1)
        .animation(BotFolderMotion.hover, value: isTarget)
        // A dragged folder pushes this one down and leaves a slot marked by an accent bar.
        .dockPadding(.top, hasGap ? 34 : 0)
        .overlay(alignment: .top) {
            if hasGap {
                RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                    .fill(style.selectedFill)
                    .overlay { Ph.folderSimple.image(size: 14, color: NSColor(Color.dockMetadataText)) }
                    .frame(height: 28)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : BotFolderMotion.spring, value: hasGap)
        .modifier(BotFolderLandingMotion(dropCount: folderDrops[folder.id] ?? 0))
        .onDrop(
            of: [
                SessionPaneDrag.pasteboardType.rawValue, BotRoomFolderDrag.pasteboardType,
                BotFolderDrag.pasteboardType.rawValue,
            ],
            delegate: SidebarListDropDelegate(
                isTargeted: dropBinding(folder.id),
                onItem: { item, _ in moveItem(item, to: folder.id) },
                additionalItemTypes: [BotRoomFolderDrag.pasteboardType],
                onFolder: { $0.move(in: folders, before: folder.id, gatewayID: gatewayID) },
                onFolderHover: { folderGapID = $0 ? folder.id : (folderGapID == folder.id ? nil : folderGapID) }))
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(style.secondaryText)
            Spacer(minLength: 0)
        }
        .frame(height: 24)
        .dockPadding(.horizontal, 8)
        .dockPadding(.top, 4)
        .accessibilityAddTraits(.isHeader)
    }

    /// A section header like a sidebar group: the name on the left, a folder mark
    /// on the right (open while expanded) that the more menu replaces on hover.
    private func folderHeader(_ folder: BotFolder, count: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
            } label: {
                DockIcon(folder.isCollapsed ? .caretRight : .caretDown, size: 10, color: style.metadataText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(folder.isCollapsed ? "Expand folder" : "Collapse folder")
            .accessibilityLabel("\(folder.isCollapsed ? "Expand" : "Collapse") \(folder.name)")
            if renamingFolderID == folder.id {
                TextField("Folder name", text: $folderName)
                    .textFieldStyle(.plain)
                    .dockFont(.metadata, weight: .semibold)
                    .focused($isRenameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renamingFolderID = nil }
                    .onChange(of: isRenameFocused) { _, focused in if !focused { commitRename() } }
            } else {
                Text(folder.name)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                if folder.isCollapsed, count > 0 {
                    Text("\(count)")
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(style.metadataText)
                        .contentTransition(.numericText(value: Double(count)))
                        .animation(BotFolderMotion.spring, value: count)
                }
            }
            Spacer(minLength: 4)
            // The menu stays mounted (just hidden) so its popover survives the pointer leaving the header.
            let showsMenu = hoveredFolderID == folder.id && renamingFolderID != folder.id
            ZStack {
                // Under a drag the folder opens and hops up to take the row.
                let isTarget = dropTarget == folder.id && !reduceMotion
                (isTarget || !folder.isCollapsed ? Ph.folderOpen : Ph.folderSimple)
                    .image(size: 14, color: NSColor(isTarget ? Color.dockPrimaryText : Color.dockMetadataText))
                    .scaleEffect(isTarget ? 1.25 : 1)
                    .rotationEffect(.degrees(isTarget ? -10 : 0))
                    .offset(y: isTarget ? -2 : 0)
                    .animation(BotFolderMotion.hover, value: isTarget)
                    .frame(width: 20, height: 20)
                    .opacity(showsMenu ? 0 : 1)
                DockMenu {
                    folderActions(folder)
                } label: {
                    Ph.dotsThree.image(size: 13, color: NSColor(Color.dockSecondaryText))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("More folder actions")
                .accessibilityLabel("More actions for \(folder.name)")
                .opacity(showsMenu ? 1 : 0)
                .allowsHitTesting(showsMenu)
            }
        }
        .frame(height: 24)
        .dockPadding(.horizontal, 8)
        .dockPadding(.top, 4)
        .contentShape(Rectangle())
        .onHover { hoveredFolderID = $0 ? folder.id : (hoveredFolderID == folder.id ? nil : hoveredFolderID) }
        .dockTapAction {
            guard renamingFolderID != folder.id else { return }
            withAnimation(reduceMotion ? nil : BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
        }
        .draggable(BotFolderDrag(folderID: folder.id, gatewayID: gatewayID)) {
            SidebarReorderDragPreview(title: folder.name, icon: .folderSimple)
        }
        .modifier(DockDragCursor(isEnabled: renamingFolderID != folder.id, isDragging: false))
        .dockContextMenu { folderActions(folder) }
    }

    @ViewBuilder
    private func folderActions(_ folder: BotFolder) -> some View {
        Button("Rename…", icon: .pencilSimple) { startRename(folder) }
        Button("New Folder", icon: .folderSimplePlus) { newFolder() }
        Divider()
        Button("Delete Folder", icon: .trash, role: .destructive) {
            withAnimation(BotFolderMotion.spring) { folders.delete(folder.id) }
        }
    }

    private func dropBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { dropTarget == key },
            set: { dropTarget = $0 ? key : (dropTarget == key ? nil : dropTarget) })
    }

    private func moveItem(_ drag: BotFolderRowDrop, to folderID: String?) {
        guard let id = drag.move(in: folders, to: folderID, gatewayID: gatewayID, bots: visibleBots) else { return }
        if folderID != nil { HermHaptics.perform(.alignment) }
        guard !reduceMotion else { return }
        if let folderID { folderDrops[folderID, default: 0] += 1 }
        landedItemID = id
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 0.6)) { if landedItemID == id { landedItemID = nil } }
        }
    }

    /// Hovering a drag over a collapsed folder opens it after a beat, like Finder.
    private func springLoadTargetFolder() async {
        guard let key = dropTarget,
            let folder = folders.folders.first(where: { $0.id == key }), folder.isCollapsed
        else { return }
        try? await Task.sleep(for: BotFolderMotion.springLoadDelay)
        guard !Task.isCancelled, dropTarget == key else { return }
        withAnimation(BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
    }

    private func newFolder() {
        let id = withAnimation(BotFolderMotion.spring) { folders.create() }
        startRename(id: id, name: "New Folder")
    }

    private func startRename(_ folder: BotFolder) { startRename(id: folder.id, name: folder.name) }

    private func startRename(id: String, name: String) {
        folderName = name
        renamingFolderID = id
        isRenameFocused = true
    }

    private func commitRename() {
        guard let id = renamingFolderID else { return }
        folders.rename(id, to: folderName)
        renamingFolderID = nil
    }
}

private struct BotFolderLandingMotion: ViewModifier {
    let dropCount: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: dropCount) { content, scale in
            content.scaleEffect(x: 1 + (1 - scale) * 0.4, y: scale, anchor: .top)
        } keyframes: { _ in
            SpringKeyframe(0.94, duration: 0.1, spring: .snappy)
            SpringKeyframe(1.03, duration: 0.16, spring: .bouncy)
            SpringKeyframe(1, duration: 0.3, spring: .smooth)
        }
    }
}
