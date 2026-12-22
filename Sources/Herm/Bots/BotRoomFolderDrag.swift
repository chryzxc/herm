import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BotRoomFolderDrag: Codable, Transferable {
    let roomID: String
    let title: String
    let gatewayID: String?

    init(room: GroupRoom, gatewayID: String?) {
        roomID = room.id
        title = room.name
        self.gatewayID = gatewayID
    }

    static let pasteboardType = "io.github.chryzxc.Herm.bot-room-folder"
    static let contentType = UTType(exportedAs: pasteboardType, conformingTo: .data)

    private var splitDrag: SessionPaneDrag {
        SessionPaneDrag(sessionID: QuickDestination.groupRoomTabID(roomID), profileID: nil, title: title)
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType)
        ProxyRepresentation(exporting: { (room: Self) in room.splitDrag })
            .exportingCondition { $0.gatewayID == nil }
    }
}

enum BotFolderRowDrop: Transferable {
    case room(BotRoomFolderDrag)
    case session(SessionPaneDrag)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (room: BotRoomFolderDrag) in Self.room(room) })
        ProxyRepresentation(importing: { (drag: SessionPaneDrag) in Self.session(drag) })
    }

    @MainActor
    func move(in store: BotFolderStore, to folderID: String?, gatewayID: String?, bots: [BotSummary]) -> String? {
        let itemID: String?
        switch self {
        case .room(let room):
            guard room.gatewayID == gatewayID else { return nil }
            itemID = "room:\(room.roomID)"
        case .session(let drag):
            guard drag.gatewayID == gatewayID else { return nil }
            itemID = BotChatsOrdering.itemID(for: drag, bots: bots)
        }
        guard let itemID, store.folderID(containing: itemID) != folderID else { return nil }
        store.move(itemID, to: folderID)
        return itemID
    }
}

extension View {
    func botRoomFolderDraggable(_ room: GroupRoom, gatewayID: String?) -> some View {
        draggable(BotRoomFolderDrag(room: room, gatewayID: gatewayID)) {
            HStack(spacing: 8) {
                DockIcon(.usersThree, size: 14, weight: .fill, color: .dockPrimaryText)
                Text(room.name)
                    .dockFont(.navigation, weight: .semibold)
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
            }
            .dockCard(padding: 10, isActive: true)
            .dockDragPreviewChrome()
        }
        .modifier(DockDragCursor(isEnabled: true, isDragging: false))
    }
}
