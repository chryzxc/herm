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
    /// HTML with its gateway images embedded; Source keeps the original text.
    @State private var html: String?
    private var kind: FilePreviewKind? { FilePreviewKind(path: path) }
    private var file: GatewayFile { GatewayFile(client: client, path: path, profileID: profileID) }
    private var hasHeader: Bool {
        if case .text(let text) = content { return !text.isEmpty && kind?.hasSourceToggle == true }
        return false
    }

    @MainActor enum Content {
        case text(String)
        case image(CGImage)
        case pdf(PDFDocument)
        case copy(URL)
        case unavailable(String)

        static func decode(_ data: Data, kind: FilePreviewKind?) async throws -> Self {
            if kind == .pdf, let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 {
                return .pdf(document)
            }
            if kind == .image {
                if let image = await image(data, maximumPixelSize: 2400) { return .image(image) }
            }
            guard kind?.usesNativeViewer != true else {
                return .unavailable("This file can’t be previewed from this gateway.")
            }
            return .text(try HermesGatewayFileRoutes.text(from: data))
        }

        static func image(_ data: Data, maximumPixelSize: Int) async -> CGImage? {
            await Task.detached(priority: .utility) {
                if let source = CGImageSourceCreateWithData(data as CFData, nil),
                    let image = AttachmentThumbnailLoader.thumbnail(from: source, maximumPixelSize: maximumPixelSize)
                {
                    return image
                }
                // ImageIO cannot decode SVG; AppKit can.
                guard let vector = NSImage(data: data), vector.size.width > 0, vector.size.height > 0 else {
                    return nil
                }
                let scale = min(2, CGFloat(maximumPixelSize) / max(vector.size.width, vector.size.height))
                var rect = CGRect(
                    x: 0, y: 0, width: vector.size.width * scale, height: vector.size.height * scale)
                return vector.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            }.value
        }
    }

    var body: some View {
        Group {
            switch content {
            case .text(let text) where text.isEmpty:
                DockEmptyState(title: "This file is empty", icon: .fileText)
                    .dockPadding(DockSpacing.inspectorInset)
            case .text(let text):
                FileDocumentPreview(
                    kind: kind, text: text, html: html, showsSource: $showsSource,
                    tools: AnyView(GatewayDownloadButton(file: file))
                ) {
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
            case .copy(let url):
                FileQuickLook(url: url)
            case .unavailable(let issue):
                DockEmptyState(title: "Remote file unavailable", detail: issue, icon: .warning)
                    .dockPadding(DockSpacing.inspectorInset)
            case nil:
                DockLoadingState(title: "Loading remote file…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if !hasHeader {
                DockFloatingToolbar { GatewayDownloadButton(file: file) }
                    .fixedSize()
                    .dockPadding(10)
            }
        }
        .task(id: path) {
            content = nil
            html = nil
            do {
                let rpc = HermesControlRPC(client: client)
                if kind == .quickLook {
                    let copy = try await rpc.gatewayFileCopy(path: path, profileID: profileID)
                    if !Task.isCancelled { content = .copy(copy) }
                    return
                }
                let data = try await rpc.gatewayFileData(path: path, profileID: profileID)
                guard !Task.isCancelled else { return }
                let loaded = try await Content.decode(data, kind: kind)
                var rendered: String?
                if kind == .html, case .text(let text) = loaded {
                    rendered = await HermesInlinePreview.embedRemoteImages(
                        text, file: path, rpc: rpc, profileID: profileID)
                }
                guard !Task.isCancelled else { return }
                html = rendered
                content = loaded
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
