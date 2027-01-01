import AppKit
import Combine
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    /// Text keeps its normal paste. Browsers add the image's URL or name as a
    /// one-token string beside the bitmap; that still counts as an image paste.
    static func pasteboardHoldsImageOnly(_ pasteboard: NSPasteboard) -> Bool {
        // Finder supplies an icon bitmap alongside the actual file URLs.
        guard AttachmentPopoverFileSelection.fileURLs(from: pasteboard).isEmpty else { return false }
        guard pasteboard.types?.contains(where: { $0 == .png || $0 == .tiff }) == true else { return false }
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return true
        }
        return text.isEmpty || !text.contains(where: \.isWhitespace)
    }

    @discardableResult
    func pasteImageFromPasteboard() -> Bool {
        let pasteboard = NSPasteboard.general
        guard Self.pasteboardHoldsImageOnly(pasteboard) else { return false }
        let imageType = pasteboard.availableType(from: [.png, .tiff])
        guard let imageType else {
            return false
        }
        guard let data = pasteboard.data(forType: imageType),
            let nsImage = NSImage(data: data)
        else {
            pendingAttachmentError = "Could not paste image: the clipboard image could not be read."
            return false
        }
        // A PNG clipboard is written as-is; re-encoding a full screenshot blocked the paste for frames.
        return stageImage(nsImage, pngData: imageType == .png ? data : nil, tiffData: imageType == .tiff ? data : nil)
    }

    func stageImageFile(at url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let nsImage = NSImage(contentsOf: url) else {
            pendingAttachmentError = "Could not attach image: \(url.lastPathComponent) could not be read."
            DebugLog.write("model: could not load image at \(url.path)")
            return
        }
        pendingImages.append(ImageAttachment(image: nsImage, fileURL: url))
        DebugLog.write("model: picked image \(url.lastPathComponent)")
    }

    /// Adds a PDF beside any already staged. A rejection names its file and stays
    /// visible while the rest of a multi-file selection keeps staging.
    func stagePDFFile(at url: URL) {
        let name = url.lastPathComponent
        guard url.pathExtension.lowercased() == "pdf" else {
            pendingPDFError = "Only PDF files can be attached as documents."
            return
        }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
            let size = values.fileSize
        else {
            pendingPDFError = "The size of \(name) could not be read."
            return
        }
        guard size <= AttachmentPayload.pdfLimit else {
            pendingPDFError = "\(name) was not attached: PDF attachments are limited to 50 MB."
            return
        }
        if !pendingPDFURLs.contains(url) { pendingPDFURLs.append(url) }
    }

    func stageFile(at url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                reportAttachmentError("Choose a file. Use Folder to insert a directory path.")
                return
            }
            guard let size = values.fileSize, size <= AttachmentPayload.contextLimit else {
                reportAttachmentError("File attachments are limited to 50 MB.")
                return
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                reportAttachmentError("Could not read the selected file. Select it again.")
                return
            }
            let id = "file:" + url.standardizedFileURL.path
            guard !attachedContexts.contains(where: { $0.id == id }) else { return }
            var context = ChatContext(
                id: id, title: url.lastPathComponent,
                body: "Read the attached file \(url.lastPathComponent) as context.")
            context.kind = .file
            context.attachmentURL = url
            attachedContexts.append(context)
        } catch {
            reportAttachmentError("Could not attach file: \(Self.safeUserDiagnostic(error.localizedDescription))")
        }
    }

    func reportPDFError(_ message: String) {
        pendingPDFError = message
    }

    func reportAttachmentError(_ message: String) {
        pendingAttachmentError = message
    }

    func clearAttachmentErrors() {
        pendingAttachmentError = nil
        pendingPDFError = nil
    }

    func removePendingPDF(_ url: URL) {
        pendingPDFURLs.removeAll { $0 == url }
        pendingPDFError = nil
    }

    func removePendingImage(_ image: ImageAttachment) {
        cleanupImageAttachment(image)
        pendingImages.removeAll { $0.id == image.id }
    }

    func clearPendingImages() {
        cleanupImageAttachments(pendingImages)
        pendingImages = []
    }

    @discardableResult
    func stageImage(_ nsImage: NSImage, pngData: Data? = nil, tiffData: Data? = nil) -> Bool {
        let bytes = pngData ?? tiffData
        let bitmap = bytes == nil ? nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) : nil
        guard bytes != nil || bitmap != nil else {
            pendingAttachmentError = "Could not paste image: the image could not be encoded."
            return false
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hermes-paste-\(UUID().uuidString).png")
        let task = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let decoded = tiffData.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                    .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                let png = try AttachmentPayload.png(original: pngData, bitmap: decoded ?? bitmap)
                try Task.checkCancellation()
                try png.write(to: tempURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
                try Task.checkCancellation()
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
        // Let all composer sizes share one small preview without waiting for PNG encoding or disk I/O.
        let preview = bytes.map { data in
            Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                    return nil
                }
                return AttachmentThumbnailLoader.thumbnail(from: source, maximumPixelSize: 168)
            }
        }
        let image = ImageAttachment(
            image: nsImage, fileURL: tempURL, ownsTemporaryFile: true, staging: task, pasteThumbnail: preview)
        pendingImages.append(image)
        Task { [weak self] in
            do { try await task.value } catch {
                guard let self, pendingImages.contains(where: { $0.id == image.id }) else { return }
                pendingAttachmentError = "Could not paste image: \(Self.safeUserDiagnostic(error.localizedDescription))"
            }
        }
        return true
    }

    /// Reads the image's text on-device and stages it in the draft; the image itself stays attached.
    func stageText(from attachment: ImageAttachment) async {
        guard extractingImageTextIDs.insert(attachment.id).inserted else { return }
        defer { extractingImageTextIDs.remove(attachment.id) }
        let session = navigationSessionID
        let text = await ImageTextRecognizer.text(in: attachment.image)
        guard navigationSessionID == session, pendingImages.contains(where: { $0.id == attachment.id }) else { return }
        guard let text else {
            pendingAttachmentError = "No text was found in that image."
            return
        }
        stageDraft(text)
    }

    func cleanupImageAttachments(_ attachments: [ImageAttachment]) {
        attachments.forEach(cleanupImageAttachment)
    }

    func cleanupImageAttachment(_ attachment: ImageAttachment?) {
        if let attachment { Self.removeOwnedImageFile(attachment) }
    }

    nonisolated static func removeOwnedImageFile(_ attachment: ImageAttachment) {
        guard attachment.ownsTemporaryFile else { return }
        attachment.pasteThumbnail?.cancel()
        attachment.staging?.cancel()
        try? FileManager.default.removeItem(at: attachment.fileURL)
    }
}
