import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BrowserFrameSequence: Sendable {
    struct Frame: Identifiable, Sendable {
        let id = UUID()
        let image: CGImage
        let viewport: String?
        let time: TimeInterval
        var included = true
        var note = ""
    }

    static let limit = 12
    var frames: [Frame] = []
    var selected: [Frame] { frames.filter(\.included) }

    mutating func append(_ image: CGImage, viewport: String?, time: TimeInterval) -> Bool {
        guard frames.count < Self.limit, max(image.width, image.height) <= 640 else { return false }
        if let first = frames.first, first.image.width != image.width || first.image.height != image.height {
            return false
        }
        frames.append(Frame(image: image, viewport: viewport, time: time))
        return true
    }

    mutating func move(_ id: UUID, by delta: Int) {
        guard let index = frames.firstIndex(where: { $0.id == id }), frames.indices.contains(index + delta) else {
            return
        }
        frames.swapAt(index, index + delta)
    }

    func encoded() -> Data? {
        let chosen = selected
        let data = NSMutableData()
        guard !chosen.isEmpty,
            let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, chosen.count, nil)
        else { return nil }
        let options = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.75]] as CFDictionary
        for frame in chosen { CGImageDestinationAddImage(destination, frame.image, options) }
        guard CGImageDestinationFinalize(destination), data.length <= 25 * 1024 * 1024,
            let result = CGImageSourceCreateWithData(data, nil), CGImageSourceGetCount(result) == chosen.count
        else { return nil }
        return data as Data
    }
}
