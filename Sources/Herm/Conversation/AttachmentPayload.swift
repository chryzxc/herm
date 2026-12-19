import Foundation

enum AttachmentPayload {
    static let imageLimit = 25 * 1024 * 1024
    static let pdfLimit = 25 * 1024 * 1024
    static let contextLimit = 8 * 1024 * 1024
    static let batchLimit = 50 * 1024 * 1024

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
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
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
