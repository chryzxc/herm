import SwiftUI

struct ComposerPasteRecovery {
    let id: String
    let text: String
    let draft: String
    let caret: Int

    var insertion: (text: String, caret: Int)? {
        let range = NSRange(location: caret, length: 0)
        guard text.utf8.count <= 128 * 1024, let position = Range(range, in: draft) else { return nil }
        return (draft.replacingCharacters(in: position, with: text), caret + text.utf16.count)
    }
}

struct ComposerRecallImages: View {
    let model: DockModel
    let index: Int

    var body: some View {
        let history = model.messages.filter {
            $0.role == .user && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if history.indices.contains(index), history[index].text == model.draft {
            let message = history[index]
            let owner = model.composerDraftKey
            if !message.images.isEmpty || !message.attachmentURLs.isEmpty || !message.restoredImageURLs.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Text("Prior context").dockFont(.metadata)
                        ForEach(message.images.indices, id: \.self) { offset in
                            let image = message.images[offset]
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 56, height: 44)
                            Button("Attach image \(offset + 1)") {
                                guard model.composerDraftKey == owner, model.draft == message.text,
                                    model.messages.contains(where: { $0.id == message.id && $0.images.contains { $0 === image } })
                                else { return }
                                _ = model.stageImage(image)
                            }.buttonStyle(.dockSecondary)
                        }
                        ForEach(message.attachmentURLs + message.restoredImageURLs, id: \.self) { url in
                            Text("\(url.lastPathComponent) · Select file again").dockFont(.metadata)
                        }
                    }
                }
            }
        }
    }
}

struct ComposerImagePreparation: View {
    let image: ImageAttachment
    @State private var preparing = true
    var body: some View {
        Group {
            if preparing && image.staging != nil {
                Text("Preparing…").dockFont(.metadata)
            }
        }
        .task(id: image.id) {
            try? await image.waitForStaging()
            if !Task.isCancelled { preparing = false }
        }
    }
}

struct ComposerQuoteSource: View {
    let model: DockModel
    let quote: ReplyQuote
    @State private var showing = false

    var body: some View {
        HStack {
            Button("Show original") { showing = true }.buttonStyle(.dockSecondary)
                .popover(isPresented: $showing) {
                    ScrollView { source.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(width: 360, height: 240).padding().dockMenuSurface()
                }
            TextField("Note for this reply", text: Binding(
                get: { model.replyQuote?.note ?? "" },
                set: { value in
                    guard model.replyQuote?.sourceID == quote.sourceID else { return }
                    var updated = quote
                    updated.note = value
                    model.replyQuote = updated
                }))
        }
    }

    private var source: Text {
        guard let message = model.messages.first(where: { $0.id == quote.sourceID }) else {
            return Text("The original message is no longer loaded in this chat.")
        }
        let text = GenerativeUIIntegration.readableText(message)
        let passage = quote.selection ?? String(text.prefix(140))
        guard !passage.isEmpty, let range = text.range(of: passage),
            text[range.upperBound...].range(of: passage) == nil else {
            return Text("The passage changed or cannot be uniquely located.\n\n" + text)
        }
        return Text(String(text[..<range.lowerBound].suffix(240)))
            + Text(passage).bold().foregroundColor(.dockAccent)
            + Text(String(text[range.upperBound...].prefix(240)))
    }
}
