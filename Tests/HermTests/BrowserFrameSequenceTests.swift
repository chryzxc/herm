import Foundation
import ImageIO

#if PREVIEW_FRAMES
    @main
    struct FrameCheck {
        static func main() {
            checkFrames()
            print("Frame selection and animated PNG round trip passed")
        }
    }
#else
    import Testing
    @testable import Herm

    struct BrowserFrameSequenceTests {
        @Test func selectionAndEncoding() { checkFrames() }
    }
#endif

private func checkFrames() {
    var sequence = BrowserFrameSequence()
    let context = CGContext(
        data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for index in 0..<3 {
        context.setFillColor(gray: CGFloat(index) / 2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        precondition(sequence.append(context.makeImage()!, viewport: nil, time: Double(index)))
    }
    sequence.frames[1].included = false
    sequence.move(sequence.frames[0].id, by: 2)
    precondition(sequence.selected.map(\.time) == [2, 0])
    let data = sequence.encoded()!
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    precondition(CGImageSourceGetCount(source) == 2)
    sequence.frames.removeAll()
    precondition(sequence.encoded() == nil)
}
