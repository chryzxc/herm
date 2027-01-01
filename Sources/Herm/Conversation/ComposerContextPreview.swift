import SwiftUI

struct ComposerContextPreview: View {
    let context: ChatContext
    var insertAsText: ((String) -> Void)?
    @State private var fullText: String?
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        DockModal(title: context.title, width: nil) {
            ScrollView {
                Text(text.isEmpty ? context.body : text).dockFont(.body).textSelection(.enabled).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            if let fullText, let insertAsText {
                Button("Paste as text") {
                    insertAsText(fullText)
                    dismiss()
                }.buttonStyle(.dockSecondary)
            }
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(.dockSecondary)
        }.foregroundStyle(Color.dockPrimaryText).frame(width: 540, height: 420)
            .task(id: context.attachmentURL) {
                fullText = nil
                text = ""
                guard let url = context.attachmentURL else { return }
                let worker = Task.detached(priority: .userInitiated) { Self.preview(at: url) }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                fullText = result?.full
                text = result?.display ?? "Attachment is unavailable. The reference has been kept."
            }
    }

    nonisolated static func preview(at url: URL) -> (full: String, display: String)? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled, url.isFileURL,
            let data = try? AttachmentPayload.read(url, maximumBytes: AttachmentPayload.contextLimit),
            !Task.isCancelled, let full = String(data: data, encoding: .utf8)
        else { return nil }
        let prefix = full.prefix(256 * 1024)
        return (full, prefix.endIndex == full.endIndex ? full : String(prefix) + "\nPreview truncated.")
    }
}
