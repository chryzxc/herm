import ImageIO
import PDFKit
import SwiftUI

/// Gateway paths are labels only. Never pass one to a local file reader or Quick Look.
struct GatewayFilePreviewView: View {
    let client: HermesRPCClientProtocol
    let path: String
    let profileID: String?
    @State private var showsSource = false
    @State private var content: Content?
    private var kind: FilePreviewKind? { FilePreviewKind(path: path) }

    @MainActor enum Content {
        case text(String)
        case image(CGImage)
        case pdf(PDFDocument)
        case unavailable(String)

        static func decode(_ data: Data, kind: FilePreviewKind?) async throws -> Self {
            if kind == .pdf, let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 {
                return .pdf(document)
            }
            if kind == .image {
                let image = await Task.detached(priority: .utility) {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil as CGImage? }
                    return AttachmentThumbnailLoader.thumbnail(from: source, maximumPixelSize: 2400)
                }.value
                if let image { return .image(image) }
            }
            guard kind?.usesNativeViewer != true else {
                return .unavailable("This file can’t be previewed from this gateway.")
            }
            return .text(try HermesGatewayFileRoutes.text(from: data))
        }
    }

    var body: some View {
        Group {
            switch content {
            case .text(let text) where text.isEmpty:
                DockEmptyState(title: "This file is empty", icon: .fileText)
                    .dockPadding(DockSpacing.inspectorInset)
            case .text(let text):
                FileDocumentPreview(kind: kind, text: text, showsSource: $showsSource) {
                    ScrollView {
                        Text(verbatim: text)
                            .dockFont(.body, design: .monospaced)
                            .foregroundStyle(Color.dockPrimaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .dockPadding(DockSpacing.inspectorInset)
                    }
                }
            case .image(let image):
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            case .pdf(let document):
                GatewayPDFPreview(document: document)
            case .unavailable(let issue):
                DockEmptyState(title: "Remote file unavailable", detail: issue, icon: .warning)
                    .dockPadding(DockSpacing.inspectorInset)
            case nil:
                DockLoadingState(title: "Loading remote file…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: path) {
            content = nil
            do {
                let data = try await HermesControlRPC(client: client).gatewayFileData(path: path, profileID: profileID)
                guard !Task.isCancelled else { return }
                let loaded = try await Content.decode(data, kind: kind)
                if !Task.isCancelled { content = loaded }
            } catch {
                if !Task.isCancelled {
                    content = .unavailable(HermesDiagnosticsService.safeSummary(error.localizedDescription))
                }
            }
        }
    }
}

private struct GatewayPDFPreview: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
