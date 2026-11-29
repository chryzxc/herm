import AppKit
import ImageIO

/// Retains display-sized raster images, never the full decoded upload.
@MainActor
enum BotAvatarImages {
    static let maximumPixels = 512
    private static let byteLimit = 24 * 1_024 * 1_024
    private static var images = BotAvatarCache<Data, NSImage>(countLimit: 128, byteLimit: byteLimit)

    static func image(_ data: Data) -> NSImage? {
        if let cached = images[data] { return cached }
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let thumbnail = AttachmentThumbnailLoader.thumbnail(from: source, maximumPixelSize: maximumPixels)
        else { return NSImage(data: data) }

        let image = NSImage(cgImage: thumbnail, size: .zero)
        let pixels = thumbnail.bytesPerRow * thumbnail.height
        if data.count <= byteLimit - pixels {
            images.insert(image, for: data, cost: data.count + pixels)
        }
        return image
    }
}
