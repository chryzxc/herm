import AppKit
import SwiftUI

/// Only presentation order is local. Project IDs can repeat across agent profiles.
@MainActor @Observable
final class ChatProjectOrder {
    private let defaults: UserDefaults
    private static let key = "herm.chats.projectOrder"
    private var saved: [ProfileScopedID]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        saved =
            defaults.data(forKey: Self.key).flatMap {
                try? JSONDecoder().decode([ProfileScopedID].self, from: $0)
            } ?? []
    }

    func ordered<Row>(_ rows: [Row], sort: ChatListSort, id: (Row) -> ProfileScopedID, activity: (Row) -> Date?)
        -> [Row]
    {
        if sort == .date {
            return rows.map { ($0, activity($0) ?? .distantPast) }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        guard !saved.isEmpty else { return rows }
        var remaining = Dictionary(rows.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        let known = saved.compactMap { remaining.removeValue(forKey: $0) }
        return known + rows.filter { remaining[id($0)] != nil }
    }

    @discardableResult
    func move(_ source: ProfileScopedID, to target: ProfileScopedID, visible: [ProfileScopedID], after: Bool? = nil)
        -> Bool
    {
        guard let from = visible.firstIndex(of: source), let to = visible.firstIndex(of: target), from != to else {
            return false
        }
        let insertAfter = after ?? (from < to)
        let destination = to + (insertAfter ? 1 : 0) - (from < to ? 1 : 0)
        guard destination != from else { return false }
        var next = visible
        next.insert(next.remove(at: from), at: destination)
        // Reordering a filtered list must leave other profiles in their existing slots.
        let shown = Set(visible)
        var positions = next.makeIterator()
        var merged = saved.map { shown.contains($0) ? positions.next() ?? $0 : $0 }
        while let row = positions.next() { merged.append(row) }
        saved = merged
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.key)
        return true
    }
}

extension View {
    /// A Button consumes mouse-down before the project drag can start.
    func chatProjectDisclosure(title: String, expanded: Bool, toggle: @escaping () -> Void) -> some View {
        modifier(ChatProjectDisclosure(title: title, expanded: expanded, toggle: toggle))
    }
}

private struct ChatProjectDisclosure: ViewModifier {
    let title: String
    let expanded: Bool
    let toggle: () -> Void
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .underline(focused)
            .contentShape(Rectangle())
            .dockTapAction(perform: toggle)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(keys: [.space, .return]) { _ in
                toggle()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(expanded ? "Collapse project \(title)" : "Expand project \(title)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

struct ChatProjectReorder: ViewModifier {
    let order: ChatProjectOrder
    @Binding var sort: ChatListSort
    let gateway: String
    let id: ProfileScopedID
    let title: String
    let visible: [ProfileScopedID]
    let trailingActions: CGFloat
    let toggle: () -> Void
    @State private var after: Bool?
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if visible.count > 1 {
            content
                .opacity(dragging ? 0.45 : 1)
                .dockSelectionBackground(
                    DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius), active: after != nil,
                    fill: Color.dockAccentMuted, allowsInvert: false
                )
                .sidebarInsertionMarker(active: after != nil, after: after == true)
                .animation(reduceMotion ? nil : BotFolderMotion.hover, value: after)
                .animation(reduceMotion ? nil : BotFolderMotion.spring, value: dragging)
                .overlay { ProjectDragSurface(row: self) }
                .accessibilityAdjustableAction { direction in
                    guard let index = visible.firstIndex(of: id) else { return }
                    let next = index + (direction == .increment ? 1 : -1)
                    if visible.indices.contains(next) { _ = move(id, to: visible[next]) }
                }
        } else {
            content
        }
    }

    fileprivate func target(_ edge: Bool?) { if after != edge { after = edge } }
    fileprivate func lift(_ active: Bool) { dragging = active }

    fileprivate func move(_ source: ProfileScopedID, to target: ProfileScopedID, after: Bool? = nil) -> Bool {
        withAnimation(reduceMotion ? nil : BotFolderMotion.spring) {
            guard order.move(source, to: target, visible: visible, after: after) else { return false }
            sort = .manual
            return true
        }
    }
}

private struct ProjectDragSurface: NSViewRepresentable {
    let row: ChatProjectReorder
    func makeNSView(context: Context) -> ProjectDragView { ProjectDragView(frame: .zero) }
    func updateNSView(_ view: ProjectDragView, context: Context) { view.row = row }
}

/// Use the native drag source directly so disclosure and scrolling don't compete for a drag.
private final class ProjectDragView: NSView, NSDraggingSource {
    private static let type = NSPasteboard.PasteboardType("io.github.chryzxc.Herm.chat-project")
    var row: ChatProjectReorder?
    private var press: CGPoint?
    private var source: (gateway: String, id: ProfileScopedID)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([Self.type])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private var labelRect: NSRect {
        NSRect(x: 0, y: 0, width: max(0, bounds.width - (row?.trailingActions ?? 0)), height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard labelRect.contains(convert(point, from: superview)),
            NSApp.currentEvent?.modifierFlags.contains(.control) != true
        else { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() { addCursorRect(labelRect, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { press = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        if press != nil, labelRect.contains(convert(event.locationInWindow, from: nil)) { row?.toggle() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let row, let press, hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) >= 4
        else { return }
        self.press = nil
        let preview = ImageRenderer(content: SidebarReorderDragPreview(title: row.title, icon: .folder))
        preview.scale = window?.backingScaleFactor ?? 1
        guard let image = preview.nsImage else { return }
        let item = NSPasteboardItem()
        item.setString("project", forType: Self.type)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let point = convert(event.locationInWindow, from: nil)
        drag.setDraggingFrame(
            NSRect(
                x: point.x - 16, y: point.y - image.size.height / 2, width: image.size.width, height: image.size.height),
            contents: image)
        source = (row.gateway, row.id)
        row.lift(true)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        source = nil
        row?.lift(false)
    }

    private func placement(_ sender: NSDraggingInfo) -> (ProfileScopedID, Bool)? {
        guard let row, let source = (sender.draggingSource as? ProjectDragView)?.source,
            row.gateway == source.gateway, let from = row.visible.firstIndex(of: source.id),
            let to = row.visible.firstIndex(of: row.id), from != to
        else { return nil }
        let y = convert(sender.draggingLocation, from: nil).y
        // Adjacent rows have only one insertion edge that changes the order.
        let after = abs(from - to) == 1 ? from < to : y >= bounds.midY
        return (source.id, after)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let placement = placement(sender)
        row?.target(placement?.1)
        return placement == nil ? [] : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { row?.target(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { row?.target(nil) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { row?.target(nil) }
        guard let row, let (source, after) = placement(sender) else { return false }
        return row.move(source, to: row.id, after: after)
    }
}
