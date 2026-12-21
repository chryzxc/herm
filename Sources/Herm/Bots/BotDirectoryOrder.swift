import SwiftUI

/// An outline orders siblings together. Membership still belongs to BotFolderStore.
@MainActor
struct BotDirectoryOrder {
    enum Entry: Identifiable {
        case folder(BotFolderSection)
        case item(BotChatsItem)

        var id: String {
            switch self {
            case .folder(let section): "folder:" + section.id
            case .item(let item): item.id
            }
        }
    }

    let order: DockProfilePickerOrder
    let gateway: String
    let canReorder: Bool
    let root: [Entry]
    let siblings: [String: [String]]
    let keys: Set<String>

    init(
        sections: (folders: [BotFolderSection], loose: [BotChatsItem]), order: DockProfilePickerOrder,
        gateway: String, sort: ChatListSort, sessions: [String: [HermesSession]]
    ) {
        self.order = order
        self.gateway = gateway
        canReorder = sort == .manual
        func date(_ item: BotChatsItem) -> Date {
            switch item {
            case .room(_, let date): date
            case .bot(let bot): bot.sidebarActivity(latest: sessions[bot.id]?.first?.lastUpdatedAt)
            }
        }
        func ordered<T: Identifiable>(_ values: [T], parent: String?, activity: (T) -> Date) -> [T]
        where T.ID == String {
            if sort == .date {
                return values.map { ($0, activity($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
            }
            guard order.directoryIDs[parent ?? ""] != nil else { return values }
            let lookup = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return order.directoryOrder(values.map(\.id), parent: parent).compactMap { lookup[$0] }
        }
        var children: [String: [String]] = [:]
        let folders = sections.folders.map { section in
            let items = ordered(section.items, parent: section.id, activity: date)
            children[section.id] = items.map(\.id)
            return Entry.folder(BotFolderSection(folder: section.folder, items: items))
        }
        root = ordered(folders + sections.loose.map(Entry.item), parent: nil) { entry in
            switch entry {
            case .folder(let section): section.items.first.map(date) ?? .distantPast
            case .item(let item): date(item)
            }
        }
        children[""] = root.map(\.id)
        siblings = children
        keys = Set(children.values.joined())
    }

    func move(
        _ key: String, beside target: String?, after: Bool, parent: String?, store: BotFolderStore, bots: [BotSummary]
    ) {
        guard canReorder, keys.contains(key), key != target, let rows = siblings[parent ?? ""],
            target == nil || rows.contains(where: { $0 == target })
        else { return }
        if key.hasPrefix("folder:") {
            guard parent == nil else { return }
        } else if store.folderID(containing: key) != parent {
            store.move(key, to: parent)
        }
        order.place(key, beside: target, after: after, siblings: rows, parent: parent, bots: bots)
    }
}

private enum DirectoryDrag: Transferable {
    case bot(SessionAgentDrag)
    case room(BotRoomFolderDrag)
    case folder(BotFolderDrag)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (agent: SessionAgentDrag) in Self.bot(agent) })
        ProxyRepresentation(importing: { (room: BotRoomFolderDrag) in Self.room(room) })
        ProxyRepresentation(importing: { (folder: BotFolderDrag) in Self.folder(folder) })
    }

    func key(gateway: String, gatewayID: String?) -> String? {
        switch self {
        case .bot(let bot): bot.gateway == gateway ? "bot:" + bot.id : nil
        case .room(let room): room.gatewayID == gatewayID ? "room:" + room.roomID : nil
        case .folder(let folder): folder.gatewayID == gatewayID ? "folder:" + folder.folderID : nil
        }
    }
}

struct DirectoryDropTarget: ViewModifier {
    let directory: BotDirectoryOrder?
    let gatewayID: String?
    let store: BotFolderStore
    let bots: [BotSummary]
    let target: String?
    var parent: String?
    var folder: String?
    @Binding var hover: String?
    @State private var height: CGFloat = 0
    @State private var targeted = false
    @State private var draggingFolder = false
    @State private var after = false
    @State private var centered = false

    private func inside(_ y: CGFloat) -> Bool {
        folder != nil && y > height * 0.25 && y < height * 0.75
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let directory, directory.canReorder {
            let types =
                [SessionAgentDrag.pasteboardType, BotRoomFolderDrag.pasteboardType]
                + (parent == nil ? [BotFolderDrag.pasteboardType.rawValue] : [])
            let filing = !draggingFolder && centered
            content
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    height = $0
                }
                .sidebarInsertionMarker(active: targeted && !filing, after: after)
                .onDrop(
                    of: types,
                    delegate: SidebarListDropDelegate<DirectoryDrag>(
                        isTargeted: $targeted,
                        onItem: { payload, point in
                            guard let key = payload.key(gateway: directory.gateway, gatewayID: gatewayID) else {
                                return
                            }
                            let file = !key.hasPrefix("folder:") && inside(point.y)
                            directory.move(
                                key, beside: file ? nil : target, after: point.y >= height / 2,
                                parent: file ? folder : parent, store: store, bots: bots)
                        },
                        itemType: types[0], additionalItemTypes: Array(types.dropFirst()),
                        onFolderHover: { draggingFolder = $0 },
                        onItemHover: { point in
                            let below = point.y >= height / 2
                            if after != below { after = below }
                            let center = inside(point.y)
                            if centered != center { centered = center }
                        })
                )
                .onChange(of: targeted && filing) { _, active in
                    if active { hover = folder } else if hover == folder { hover = nil }
                }
                .accessibilityAdjustableAction { direction in
                    guard let target, let rows = directory.siblings[parent ?? ""],
                        let index = rows.firstIndex(of: target)
                    else { return }
                    let next = index + (direction == .increment ? 1 : -1)
                    guard rows.indices.contains(next) else { return }
                    directory.move(
                        target, beside: rows[next], after: next > index, parent: parent, store: store, bots: bots)
                }
        } else {
            content
        }
    }
}
