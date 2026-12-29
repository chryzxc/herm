import CoreGraphics
import Foundation

#if PREVIEW_CHECKS
    @main
    struct PreviewCheck {
        static func main() {
            checkPreview()
            print("Browser preview checks passed")
        }
    }
#else
    import Testing
    @testable import Herm

    struct BrowserPreviewChecks {
        @Test func scalingAndRecentChecks() { checkPreview() }
    }
#endif

private func checkPreview() {
    let css = CGSize(width: 1280, height: 800)
    let panel = CGSize(width: 320, height: 600)
    let metrics = BrowserPreviewMetrics(css: css, panel: panel, factor: 0.8)
    precondition(metrics.scale == 0.2 && metrics.css == css)
    var history = BrowserPreviewHistory()
    history.choose(390)
    history.choose(768)
    history.choose(390)
    precondition(history.recent == [390, 768])
    history.restore()
    precondition(history.width == 0 && history.factor == 1)
    precondition(!BrowserCapturePolicy.allows(URL(string: "https://example.org/login")))
    precondition(!BrowserCapturePolicy.allows(URL(string: "https://example.org/?code=a")))
    precondition(BrowserCapturePolicy.allows(URL(string: "https://example.org/demo")))
}
