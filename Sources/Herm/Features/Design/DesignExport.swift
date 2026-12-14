import AppKit
import UniformTypeIdentifiers

extension DesignArtwork {
    static func pdf(_ scene: DesignScene) throws -> Data {
        let data = NSMutableData()
        guard !scene.boards.isEmpty, let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let layers = Dictionary(grouping: scene.nodes, by: \.board)
        for board in scene.boards {
            var page = CGRect(origin: .zero, size: board.frame.size)
            context.beginPage(mediaBox: &page)
            NSGraphicsContext.saveGraphicsState()
            context.translateBy(x: 0, y: page.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            draw(board, layers: layers[board.id] ?? [])
            NSGraphicsContext.restoreGraphicsState()
            context.endPage()
        }
        context.closePDF()
        guard data.length > 0 else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    static func export(_ scene: DesignScene, workspace: DesignWorkspace) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Design.pdf"
        panel.title = "Export artboards as PDF"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try pdf(scene).write(to: url, options: .atomic)
            } catch {
                workspace.notice = "Export failed. " + HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
        }
    }
}
