#if PREVIEW_RENDER
    import SwiftUI

    @main
    struct PreviewFlowRenderer {
        @MainActor static func main() throws {
            _ = NSApplication.shared
            let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let block = TerminalCommandBlock(
                command: "make test", started: .now,
                output: "Checking navigation…\n12 checks passed", status: "Exit 0 · 1.4s")
            let comparison = TerminalEnvironmentSummary(entries: [
                ("Host", "This Mac", "build.example.org"), ("Transport", "local", "ssh"),
                ("Shell", "zsh · login", "Host login shell"), ("Backend", "local", "Not reported"),
                ("Start folder", "/work/demo", "/srv/demo"), ("Branch", "main", "topic"),
            ])
            try render(TerminalReviewSummary(block: block), width: 360, at: directory, name: "command")
            try render(comparison, width: 420, at: directory, name: "comparison")
            guard let source = NSImage(contentsOf: directory.appendingPathComponent("frame.png")),
                let image = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { throw CocoaError(.fileReadUnknown) }
            for width in [320, 600] {
                let panel = CGSize(width: width, height: 700)
                let metrics = BrowserPreviewMetrics(css: CGSize(width: 390, height: 268), panel: panel, factor: 1)
                let content = VStack(alignment: .leading, spacing: 12) {
                    BrowserStepSummary(
                        number: 1, note: "Open the product list.", viewport: metrics.label,
                        image: image, detached: false)
                    Divider()
                    BrowserStepSummary(
                        number: 2, note: "Change the sort order and check the first result.",
                        viewport: metrics.label, image: nil, detached: false)
                }
                try render(
                    content, width: CGFloat(width), at: directory, name: "storyboard-\(width)",
                    scheme: width == 600 ? .dark : .light)
            }
        }

        @MainActor static func render(
            _ view: some View, width: CGFloat, at url: URL, name: String,
            scheme: ColorScheme = .light
        ) throws {
            let content = view.frame(width: width, alignment: .leading).padding(16)
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let target = url.appendingPathComponent(name + ".png")
            try data.write(to: target, options: .atomic)
            print(target.path, image.width, image.height, data.count)
        }
    }
#endif
