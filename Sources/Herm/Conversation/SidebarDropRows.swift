import SwiftUI

/// Row frames for a list whose drags arrive at one drop destination; see `SidebarDropHost`.
@MainActor
final class SidebarDropRows<ID: Hashable> {
    @MainActor @Observable
    final class Row {
        /// The edge a drag would land on. Observed only by its own row.
        fileprivate(set) var after: Bool?
        @ObservationIgnored fileprivate(set) var frame = CGRect.null
    }

    private var rows: [ID: Row] = [:]
    /// The list's top in its drop destination, which stays put while the list scrolls.
    fileprivate(set) var origin: CGFloat = 0
    private weak var marked: Row?

    func report(_ row: Row, id: ID, frame: CGRect) {
        row.frame = frame
        rows[id] = row
    }

    /// A row that moved between folders is mounted twice while it animates. Keep the newer one.
    func remove(_ row: Row, id: ID) {
        if marked === row { mark(nil) }
        if rows[id] === row { rows[id] = nil }
    }

    /// The nearest row, and how far down it the pointer is: 0 at its top, 1 at its bottom.
    func hit(_ y: CGFloat) -> (id: ID, fraction: CGFloat)? {
        let y = y - origin
        func distance(_ row: Row) -> CGFloat { max(row.frame.minY - y, y - row.frame.maxY, 0) }
        // At a shared edge prefer the following row, independently of dictionary order.
        // Avoid allocating a filtered dictionary on every pointer update.
        let candidates = rows.lazy.filter { $0.value.frame.height > 0 }
        let nearest = candidates.min { lhs, rhs in
            let left = distance(lhs.value)
            let right = distance(rhs.value)
            return left == right ? lhs.value.frame.minY > rhs.value.frame.minY : left < right
        }
        guard let (id, row) = nearest else { return nil }
        return (id, min(max((y - row.frame.minY) / row.frame.height, 0), 1))
    }

    func mark(_ id: ID?, after: Bool = false) {
        let row = id.flatMap { rows[$0] }
        if marked !== row { marked?.after = nil }
        marked = row
        if let row, row.after != after { row.after = after }
    }
}

private struct SidebarDropRow<ID: Hashable>: ViewModifier {
    let rows: SidebarDropRows<ID>
    let id: ID
    @State private var row = SidebarDropRows<ID>.Row()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(sidebarDropSpace))
            } action: {
                rows.report(row, id: id, frame: $0)
            }
            .onAppear { rows.report(row, id: id, frame: row.frame) }
            .onDisappear { rows.remove(row, id: id) }
            .sidebarInsertionMarker(active: row.after != nil, after: row.after == true)
    }
}

private let sidebarDropSpace = "sidebar-drop-list"

/// Drop destination for the lists inside one scroll view. SwiftUI registers an `.onDrop` with
/// AppKit again whenever it moves, so any inside scrolling content costs every frame several
/// milliseconds. This one sits on the fixed viewport and forwards to the list under the pointer.
@MainActor
final class SidebarDropHost: DropDelegate {
    @MainActor
    final class Zone {
        fileprivate(set) var delegate: (any DropDelegate)?
        fileprivate(set) var frame = CGRect.null

        init(delegate: (any DropDelegate)? = nil, frame: CGRect = .null) {
            self.delegate = delegate
            self.frame = frame
        }

        fileprivate func receive(_ delegate: any DropDelegate) { self.delegate = delegate }
    }

    static let types =
        DirectoryDrag.types + [PinnedSessionDrag.pasteboardType, SessionRailSection.pasteboardType.rawValue]
    static let space = "sidebar-drop-host"

    private var zones: [ObjectIdentifier: Zone] = [:]
    private var current: Zone?

    func add(_ zone: Zone) { zones[ObjectIdentifier(zone)] = zone }
    func remove(_ zone: Zone) { zones[ObjectIdentifier(zone)] = nil }

    func zone(at point: CGPoint) -> Zone? {
        zones.values.first { $0.frame.minY <= point.y && point.y < $0.frame.maxY }
    }

    private func target(_ info: DropInfo) -> Zone? {
        zone(at: info.location).flatMap { $0.delegate?.validateDrop(info: info) == true ? $0 : nil }
    }

    func validateDrop(info: DropInfo) -> Bool {
        zones.values.contains { $0.delegate?.validateDrop(info: info) == true }
    }

    func dropEntered(info: DropInfo) { _ = dropUpdated(info: info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let next = target(info)
        if next !== current {
            current?.delegate?.dropExited(info: info)
            current = next
            next?.delegate?.dropEntered(info: info)
        }
        return next?.delegate?.dropUpdated(info: info) ?? DropProposal(operation: .forbidden)
    }

    func dropExited(info: DropInfo) {
        current?.delegate?.dropExited(info: info)
        current = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { current = nil }
        let next = target(info)
        if next !== current { current?.delegate?.dropExited(info: info) }
        return next?.delegate?.performDrop(info: info) ?? false
    }
}

private struct SidebarDropHostKey: EnvironmentKey {
    static let defaultValue: SidebarDropHost? = nil
}

extension EnvironmentValues {
    fileprivate var sidebarDropHost: SidebarDropHost? {
        get { self[SidebarDropHostKey.self] }
        set { self[SidebarDropHostKey.self] = newValue }
    }
}

private struct SidebarDropHosting: ViewModifier {
    @State private var host = SidebarDropHost()

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarDropHost, host)
            .coordinateSpace(.named(SidebarDropHost.space))
            .onDrop(of: SidebarDropHost.types, delegate: host)
    }
}

private struct SidebarDropList: ViewModifier {
    let types: [String]
    let delegate: any DropDelegate
    let moved: @MainActor (CGFloat) -> Void
    @Environment(\.sidebarDropHost) private var host
    @State private var zone = SidebarDropHost.Zone()

    func body(content: Content) -> some View {
        let content = content.coordinateSpace(.named(sidebarDropSpace))
        if let host {
            // The zone is not observed: this only hands the host the current closures.
            let _ = zone.receive(delegate)
            content
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(SidebarDropHost.space))
                } action: {
                    zone.frame = $0
                    moved($0.minY)
                }
                .onAppear { host.add(zone) }
                .onDisappear { host.remove(zone) }
        } else {
            AnyView(dropping(content, delegate))
        }
    }

    private func dropping<D: DropDelegate>(_ content: some View, _ delegate: D) -> any View {
        content.onDrop(of: types, delegate: delegate)
    }
}

extension View {
    /// Reports this row to its list's `sidebarDropList` and draws the insertion marker.
    func sidebarDropRow<ID: Hashable>(_ id: ID, in rows: SidebarDropRows<ID>) -> some View {
        modifier(SidebarDropRow(rows: rows, id: id))
    }

    /// Put this on the scroll view, outside its scrolling content.
    func sidebarDropHost() -> some View { modifier(SidebarDropHosting()) }

    /// Takes drops through the surrounding `sidebarDropHost`, or directly where there is none.
    @ViewBuilder
    func sidebarDropList(of types: [String], enabled: Bool, delegate: some DropDelegate) -> some View {
        if enabled {
            modifier(SidebarDropList(types: types, delegate: delegate, moved: { _ in }))
        } else {
            self
        }
    }

    /// The delegate finds its row with `SidebarDropRows.hit`.
    @ViewBuilder
    func sidebarDropList<ID: Hashable>(
        _ rows: SidebarDropRows<ID>, of types: [String], enabled: Bool, delegate: some DropDelegate
    ) -> some View {
        if enabled {
            modifier(SidebarDropList(types: types, delegate: delegate, moved: { rows.origin = $0 }))
        } else {
            self
        }
    }
}
