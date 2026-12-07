import QuickLookUI
import SwiftUI

struct KanbanAttachmentPreview: View {
    let attachment: KanbanAttachmentSummary
    let model: DockModel
    @State private var content: ArtifactTextPreview.Content?

    var body: some View {
        DockModal(title: attachment.name, width: nil, contentPadding: 0) {
            Group {
                switch content {
                case .text(let text, let truncated):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if attachment.name.lowercased().hasSuffix(".md") {
                                MarkdownMessageView(markdown: text, cacheKey: "attachment:\(attachment.id)")
                            } else {
                                Text(verbatim: text).dockFont(.metadata, weight: .regular, design: .monospaced)
                            }
                            if truncated {
                                Text("Preview truncated.").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dockPadding(20)
                    }
                case .binary:
                    if model.sharesMacWorkspace, let path = attachment.storedPath {
                        KanbanQuickLook(url: URL(fileURLWithPath: path))
                    } else {
                        unavailable("This file type can’t be previewed from this gateway.")
                    }
                case .missing:
                    unavailable("Herm couldn’t read this attachment. It may have moved or been deleted.")
                case nil:
                    DockLoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 600, idealWidth: 760, minHeight: 450, idealHeight: 600)
        .task {
            guard let path = attachment.storedPath, path.hasPrefix("/") else {
                content = .missing
                return
            }
            content = await ArtifactTextPreview.Content.load(
                URL(fileURLWithPath: path), gatewayPath: path, profileID: model.profileScopeID, model: model)
        }
    }

    private func unavailable(_ message: String) -> some View {
        Text(message)
            .dockFont(.body)
            .foregroundStyle(Color.dockSecondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dockPadding(20)
    }
}

private struct KanbanQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        view.previewItem = url as NSURL
    }
}
