import AppKit
import Testing

@testable import Herm

@MainActor
struct BotAvatarCacheTests {
    @Test func boundsReplacementsByCountAndByteCost() {
        var cache = BotAvatarCache<Data, String>(countLimit: 3, byteLimit: 10)
        let first = Data([0, 1])
        cache.insert("original", for: first, cost: 2)
        cache.insert("updated", for: first, cost: 3)
        #expect(cache.count == 1)
        #expect(cache.bytes == 3)
        #expect(cache[first] == "updated")
        cache.insert("large", for: Data([4]), cost: 8)
        #expect(cache[first] == nil)
        #expect(cache.bytes == 8)

        for index in 5..<200 {
            let data = Data([UInt8(index)])
            cache.insert("replacement", for: data, cost: 1)
            #expect(cache[data] == "replacement")
        }
        cache.insert("oversized", for: Data([255]), cost: 11)
        #expect(cache[Data([255])] == nil)
        #expect(cache.count == 3)
        #expect(cache.bytes == 3)
    }

    @Test func largeCustomAvatarReusesTheDisplayThumbnail() throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 3_000, pixelsHigh: 3_000, bitsPerSample: 8,
                samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try #require(bitmap.bitmapData)
        pixels.initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]))

        let first = try #require(BotAvatarImages.image(jpeg))
        let next = try #require(BotAvatarImages.image(jpeg))
        let bitmapImage = try #require(first.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(bitmapImage.width == BotAvatarImages.maximumPixels)
        #expect(bitmapImage.height == BotAvatarImages.maximumPixels)
        #expect(first === next)
    }
}
