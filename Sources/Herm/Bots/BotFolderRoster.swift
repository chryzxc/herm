import AppKit
import SwiftUI

struct BotFolderRoster<Row: View>: View {
    @ObservedObject var folders: BotFolderStore
    let gatewayID: String?
    let visibleBots: [BotSummary]
    let style: DockThemePalette
    let sections: (folders: [BotFolderSection], loose: [BotChatsItem])
    var directory: BotDirectoryOrder? = nil
    @Binding var renameRequest: String?
    /// In a Mixed list, top-level moves go to the combined order so entries can cross gateways.
    var mixedPlace: ((DirectoryDrag, String?, Bool) -> Void)? = nil
    var mixedStep: ((String, AccessibilityAdjustmentDirection) -> Void)? = nil
    @ViewBuilder let row: (BotChatsItem) -> Row
    @State private var hoveredFolderID: String?
    /// The folder header (by id) or "loose" area a drag is over.
    @State private var dropTarget: String?
    @State private var dropRows = SidebarDropRows<String>()
    @State private var dragKind = DirectoryDrag.Kind.row
    /// Mark the insertion edge without moving the folder under the pointer.
    @State private var folderInsertionID: String?
    /// A dragged folder is over the area below the folders, so it would land last.
    @State private var insertingLast = false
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
        LazyVStack(spacing: directory == nil ? 12 : DockSidebarListMetrics.rowSpacing) {
            if let directory {
                ForEach(directory.root) { entry in
                    switch entry {
                    case .folder(let section): folderSection(section)
                    case .item(let item): itemCell(item)
                    }
                }
                // Below a trailing folder a drop would land inside it; a trailing row's lower half
                // already places after it, so the slot (and its gap) appears only when needed.
                if case .folder = directory.root.last {
                    Color.clear.frame(height: 28).contentShape(Rectangle())
                        .sidebarDropRow(BotDirectoryOrder.end, in: dropRows)
                }
            } else {
                ForEach(sections.folders) { section in
                    folderSection(section)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
                    ForEach(sections.loose) { item in
                        itemCell(item)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    // Room to drop below the last row: back to the top level, or a folder to the end.
                    Color.clear.frame(height: folders.folders.isEmpty ? 0 : 44)
                }
                .sidebarInsertionMarker(active: insertingLast)
                .background {
                    RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                        .fill(dropTarget == "loose" && !insertingLast ? style.selectedFill.opacity(0.4) : .clear)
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
                        onFolderHover: { insertingLast = $0 }))
            }
        }
        .sidebarDropList(
            dropRows, of: DirectoryDrag.types, enabled: canReorder,
            delegate: SidebarListDropDelegate<DirectoryDrag>(
                isTargeted: Binding(get: { false }, set: { if !$0 { hoverDirectory(nil) } }),
                onItem: dropInDirectory,
                itemType: DirectoryDrag.types[0], additionalItemTypes: Array(DirectoryDrag.types.dropFirst()),
                onEnter: { dragKind = DirectoryDrag.Kind($0) },
                onItemHover: hoverDirectory)
        )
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

    private var canReorder: Bool { directory?.canReorder == true }

    private func directoryDrop(_ kind: DirectoryDrag.Kind, at point: CGPoint) -> (
        key: String, drop: BotDirectoryOrder.Drop
    )? {
        guard let hit = dropRows.hit(point.y),
            let drop = directory?.drop(kind, on: hit.id, fraction: hit.fraction)
        else { return nil }
        return (hit.id, drop)
    }

    private func hoverDirectory(_ point: CGPoint?) {
        var folder: String?
        switch point.flatMap({ directoryDrop(dragKind, at: $0) }) {
        case (let key, .place(_, let after, _))?: dropRows.mark(key, after: after)
        case (_, .file(let target))?:
            dropRows.mark(nil)
            folder = target
        case nil: dropRows.mark(nil)
        }
        if dropTarget != folder { dropTarget = folder }
    }

    private func dropInDirectory(_ payload: DirectoryDrag, at point: CGPoint) {
        guard let directory, let drop = directoryDrop(payload.kind, at: point)?.drop else { return }
        if case .pane(let session) = payload {
            if case .file(let folder) = drop { moveItem(.session(session), to: folder) }
            return
        }
        if let mixedPlace, case .place(let target, let after, nil) = drop {
            return mixedPlace(payload, target, after)
        }
        guard let key = payload.key(gateway: directory.gateway, gatewayID: gatewayID) else { return }
        switch drop {
        case .place(let target, let after, let parent):
            directory.move(key, beside: target, after: after, parent: parent, store: folders, bots: visibleBots)
        case .file(let folder):
            directory.move(key, beside: nil, after: true, parent: folder, store: folders, bots: visibleBots)
        }
    }

    @ViewBuilder private func reorderable(_ key: String, _ content: some View) -> some View {
        if let directory, directory.canReorder {
            content
                .sidebarDropRow(key, in: dropRows)
                .accessibilityAdjustableAction { direction in
                    // Folder children still step within their folder; top-level entries step through the mixed list.
                    if let mixedStep, directory.siblings[""]?.contains(key) == true {
                        mixedStep(key, direction)
                    } else {
                        directory.step(key, direction, store: folders, bots: visibleBots)
                    }
                }
        } else {
            content
        }
    }

    private func itemCell(_ item: BotChatsItem) -> some View {
        reorderable(item.id, row(item))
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
        let insertingBefore = folderInsertionID == folder.id
        let isTarget = dropTarget == folder.id && !insertingBefore
        return LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
            reorderable("folder:" + folder.id, folderHeader(folder, count: section.items.count))
            if !folder.isCollapsed {
                ForEach(section.items) { item in
                    itemCell(item)
                        .dockPadding(.leading, directory == nil ? 0 : 14)
                        // Lands by growing out of the header rather than sliding in.
                        .transition(
                            .asymmetric(
                                insertion: .scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity),
                                removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .topLeading))))
                }
            }
        }
        .background {
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                .fill(isTarget ? style.selectedFill.opacity(0.45) : .clear)
        }
        .animation(reduceMotion ? nil : BotFolderMotion.hover, value: isTarget)
        .sidebarInsertionMarker(active: insertingBefore)
        .modifier(BotFolderLandingMotion(dropCount: folderDrops[folder.id] ?? 0))
        .sidebarDropList(
            of: directory == nil
                ? [
                    SessionPaneDrag.pasteboardType.rawValue, BotRoomFolderDrag.pasteboardType,
                    BotFolderDrag.pasteboardType.rawValue,
                ] : [SessionPaneDrag.pasteboardType.rawValue],
            // A reorderable directory's own drop list also files chats.
            enabled: !canReorder,
            delegate: SidebarListDropDelegate(
                isTargeted: dropBinding(folder.id),
                onItem: { item, _ in moveItem(item, to: folder.id) },
                additionalItemTypes: [BotRoomFolderDrag.pasteboardType],
                onFolder: { $0.move(in: folders, before: folder.id, gatewayID: gatewayID) },
                onFolderHover: {
                    folderInsertionID = $0 ? folder.id : (folderInsertionID == folder.id ? nil : folderInsertionID)
                }))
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
        .modifier(
            FolderReorderSource(
                folder: folder, gatewayID: gatewayID,
                enabled: directory?.canReorder != false && renamingFolderID != folder.id)
        )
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
        guard !Task.isCancelled, dropTarget == key, folderInsertionID != key else { return }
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

private struct FolderReorderSource: ViewModifier {
    let folder: BotFolder
    let gatewayID: String?
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(BotFolderDrag(folderID: folder.id, gatewayID: gatewayID)) {
                SidebarReorderDragPreview(title: folder.name, icon: .folderSimple)
            }
            .modifier(DockDragCursor(isEnabled: true, isDragging: false))
        } else {
            content
        }
    }
}
