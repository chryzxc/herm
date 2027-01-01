import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AttachmentPayload {
    static func png(original: Data?, bitmap: CGImage?) throws -> Data {
        if let original {
            guard original.count <= imageLimit else { throw QuickDraftError.message("Images are limited to 25 MB.") }
            return original
        }
        let output = NSMutableData()
        guard let bitmap,
            let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw QuickDraftError.message("The image could not be encoded.") }
        CGImageDestinationAddImage(destination, bitmap, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw QuickDraftError.message("The image could not be encoded.")
        }
        guard output.length <= imageLimit else { throw QuickDraftError.message("Images are limited to 25 MB.") }
        return output as Data
    }

    static func savedPNG(at url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try read(url, maximumBytes: imageLimit)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                throw QuickDraftError.message("An image could not be saved.")
            }
            if CGImageSourceGetType(source) == UTType.png.identifier as CFString { return data }
            return try png(original: nil, bitmap: CGImageSourceCreateImageAtIndex(source, 0, nil))
        }.value
    }

    static let imageLimit = 25 * 1024 * 1024
    /// Files and PDFs share `file.attach`, so one may use the whole per-message budget.
    /// ponytail: uploads are one in-memory JSON frame; Hermes takes 256 MiB, but going higher needs path or chunked staging.
    static let batchLimit = 50 * 1024 * 1024
    static let pdfLimit = batchLimit
    static let contextLimit = batchLimit

    /// Freeze each allowance before uploading anything, including repeated URLs.
    static func preflight(_ files: [(URL, Int)], budget: Int = batchLimit) async throws -> [URL: Int] {
        guard !files.isEmpty else { return [:] }
        return try await Task.detached(priority: .userInitiated) {
            var remaining = budget
            var limits: [URL: Int] = [:]
            for (url, limit) in files {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try checkedSize(url, maximumBytes: limit)
                guard size <= remaining else {
                    throw HermesGateway.GatewayError.imageAttachFailed(
                        "Attachments exceed the per-message limit (\(budget) bytes).")
                }
                remaining -= size
                limits[url] = min(limits[url] ?? size, size)
            }
            return limits
        }.value
    }

    private static func checkedSize(_ url: URL, maximumBytes: Int) throws -> Int {
        // A reused URL can still report the previous size after the file was edited.
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try fresh.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size >= 0, size <= maximumBytes else {
            throw HermesGateway.GatewayError.imageAttachFailed(
                "Select a regular file no larger than \(maximumBytes) bytes.")
        }
        return size
    }

    static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let size = try checkedSize(url, maximumBytes: maximumBytes)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: size + 1) ?? Data()
        guard data.count == size else {
            throw HermesGateway.GatewayError.imageAttachFailed("Attachment changed while reading. Select it again.")
        }
        return data
    }

    static func encoded(at url: URL, maximumBytes: Int) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return try read(url, maximumBytes: maximumBytes).base64EncodedString()
        }.value
    }
}
