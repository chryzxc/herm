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
    private(set) var root: [Entry]
    private let rootByID: [String: Entry]
    private(set) var siblings: [String: [String]]
    /// Latest activity per top-level entry, for merging several gateways by date.
    let activity: [String: Date]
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
        func activity(_ entry: Entry) -> Date {
            switch entry {
            case .folder(let section): section.items.first.map(date) ?? .distantPast
            case .item(let item): date(item)
            }
        }
        root = ordered(folders + sections.loose.map(Entry.item), parent: nil, activity: activity)
        rootByID = Dictionary(root.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.activity =
            sort == .date ? Dictionary(root.map { ($0.id, activity($0)) }, uniquingKeysWith: { a, _ in a }) : [:]
        children[""] = root.map(\.id)
        siblings = children
        keys = Set(children.values.joined())
    }

    /// The same directory showing only `ids` at the top level, in that order: one run of a mixed list.
    func restricted(to ids: [String]) -> BotDirectoryOrder {
        var copy = self
        copy.root = ids.compactMap { rootByID[$0] }
        copy.siblings[""] = copy.root.map(\.id)
        return copy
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

enum DirectoryDrag: Transferable {
    case bot(SessionAgentDrag)
    case room(BotRoomFolderDrag)
    case folder(BotFolderDrag)
    case pane(SessionPaneDrag)

    static let types = [
        SessionAgentDrag.pasteboardType, BotRoomFolderDrag.pasteboardType, BotFolderDrag.pasteboardType.rawValue,
        SessionPaneDrag.pasteboardType.rawValue,
    ]

    /// Agent drags can also carry their main chat, so the chat comes last.
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (agent: SessionAgentDrag) in Self.bot(agent) })
        ProxyRepresentation(importing: { (room: BotRoomFolderDrag) in Self.room(room) })
        ProxyRepresentation(importing: { (folder: BotFolderDrag) in Self.folder(folder) })
        ProxyRepresentation(importing: { (pane: SessionPaneDrag) in Self.pane(pane) })
    }

    enum Kind {
        case row, folder, pane

        init(_ info: DropInfo) {
            if info.hasItemsConforming(to: [BotFolderDrag.pasteboardType.rawValue]) {
                self = .folder
            } else if info.hasItemsConforming(to: [SessionAgentDrag.pasteboardType, BotRoomFolderDrag.pasteboardType]) {
                self = .row
            } else {
                self = .pane
            }
        }
    }

    var kind: Kind {
        switch self {
        case .bot, .room: .row
        case .folder: .folder
        case .pane: .pane
        }
    }

    /// The dragged entry's gateway prefix and local key, whichever gateway it comes from.
    func source(primaryGatewayID: String) -> (prefix: String, key: String)? {
        switch self {
        case .bot(let bot): (bot.gateway, "bot:" + bot.id)
        case .room(let room): ((room.gatewayID ?? primaryGatewayID) + ":", "room:" + room.roomID)
        case .folder(let folder): ((folder.gatewayID ?? primaryGatewayID) + ":", "folder:" + folder.folderID)
        case .pane: nil
        }
    }

    func key(gateway: String, gatewayID: String?) -> String? {
        switch self {
        case .bot(let bot): bot.gateway == gateway ? "bot:" + bot.id : nil
        case .room(let room): room.gatewayID == gatewayID ? "room:" + room.roomID : nil
        case .folder(let folder): folder.gatewayID == gatewayID ? "folder:" + folder.folderID : nil
        case .pane: nil
        }
    }
}

extension BotDirectoryOrder {
    /// The space below the last row, where a drop lands last at the top level.
    static let end = ""

    enum Drop: Equatable {
        case place(beside: String?, after: Bool, parent: String?)
        case file(folder: String)
    }

    /// What a drag over a row does. Only the middle of a folder header files a row; a folder never nests.
    func drop(_ kind: DirectoryDrag.Kind, on key: String, fraction: CGFloat) -> Drop? {
        let folder = key.hasPrefix("folder:") ? String(key.dropFirst("folder:".count)) : nil
        let parent = siblings.first { !$0.key.isEmpty && $0.value.contains(key) }?.key
        let place = Drop.place(beside: key == Self.end ? nil : key, after: fraction >= 0.5, parent: parent)
        switch kind {
        case .pane: return (folder ?? parent).map(Drop.file)
        case .folder: return parent == nil ? place : nil
        case .row:
            if let folder, fraction > 0.25, fraction < 0.75 { return .file(folder: folder) }
            return place
        }
    }

    /// VoiceOver's increment and decrement move the row one place among its siblings.
    func step(_ key: String, _ direction: AccessibilityAdjustmentDirection, store: BotFolderStore, bots: [BotSummary]) {
        guard let (parent, rows) = siblings.first(where: { $0.value.contains(key) }),
            let index = rows.firstIndex(of: key)
        else { return }
        let next = index + (direction == .increment ? 1 : -1)
        guard rows.indices.contains(next) else { return }
        move(
            key, beside: rows[next], after: next > index, parent: parent.isEmpty ? nil : parent, store: store,
            bots: bots)
    }
}
