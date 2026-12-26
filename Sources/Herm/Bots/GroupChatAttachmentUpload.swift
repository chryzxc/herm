import AppKit
import Foundation

@MainActor
enum GroupChatAttachmentUpload {
    enum Source {
        case file(URL)
        case clipboardPNG(Data)
        case clipboardBitmap(CGImage)

        var name: String {
            switch self {
            case .file(let url): url.lastPathComponent
            case .clipboardPNG, .clipboardBitmap: "Pasted Image.png"
            }
        }
    }

    static func paste(
        from pasteboard: NSPasteboard, supportsAttachments: Bool,
        upload: (Source) -> Void, report: (String) -> Void
    ) -> Bool {
        guard DockModel.pasteboardHoldsImageOnly(pasteboard) else { return false }
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty, !["http", "https"].contains(URL(string: text)?.scheme?.lowercased() ?? "")
        {
            return false
        }
        guard supportsAttachments else {
            report("This gateway does not support group file attachments.")
            return true
        }
        guard let type = pasteboard.types?.first(where: { $0 == .png || $0 == .tiff }),
            let data = pasteboard.data(forType: type)
        else {
            report("Could not paste image: the clipboard image could not be read.")
            return true
        }
        guard data.count <= GroupChatStore.maxAttachmentBytes else {
            report("Could not paste image: attachments are limited to 15 MB.")
            return true
        }
        guard let image = NSImage(data: data) else {
            report("Could not paste image: the clipboard image could not be read.")
            return true
        }
        if type == .png {
            upload(.clipboardPNG(data))
        } else if let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            upload(.clipboardBitmap(bitmap))
        } else {
            report("Could not paste image: the image could not be encoded.")
        }
        return true
    }

    static func request(
        data: Data, name: String, mime: String, roomID: String, client: HermesRPCClientProtocol,
        isCurrent: () -> Bool
    ) async throws -> GroupRoomAttachment {
        guard data.count <= GroupChatStore.maxAttachmentBytes else {
            throw NSError(
                domain: "Herm.GroupChat", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "\(name) is larger than 15 MB."])
        }
        let encoded = await Task.detached(priority: .userInitiated) { data.base64EncodedString() }.value
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let result = try await client.request(
            HermesFeatureIDs.ID.groupsAttachmentUpload.rawValue,
            params: [
                "room_id": roomID, "upload_id": UUID().uuidString.lowercased(),
                "kind": GroupRoomAttachment.kind(forMIME: mime), "name": name, "mime": mime,
                "data_base64": encoded,
            ])
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard let attachment = GroupRoomAttachment(result) else { throw CocoaError(.fileReadCorruptFile) }
        return attachment
    }
}
