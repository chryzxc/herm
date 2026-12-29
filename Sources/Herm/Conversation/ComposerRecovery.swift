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

struct ComposerRecall: Equatable {
    let text: String
    let snippets: [ChatContext]

    init(text: String, contexts: [ChatContext], quote: ReplyQuote?) {
        self.text = contexts.compactMap(\.inlineToken).reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
        var snippets = contexts.compactMap { context -> ChatContext? in
            guard context.attachmentURL == nil, context.sharedBrowserTab == nil, context.browserReviewImages == nil,
                context.kind != .capture, context.kind != .file, !context.body.isEmpty else { return nil }
            return ChatContext(id: context.id, title: context.title, body: context.body)
        }
        if let quote {
            snippets.append(ChatContext(id: UUID().uuidString, title: "Quote · " + quote.author, body: quote.composing("")))
        }
        self.snippets = snippets
    }
}

extension ChatMessage {
    var recallText: String { recall?.text ?? text }
}

struct ComposerRecallPreview: View {
    let model: DockModel
    let index: Int

    var body: some View {
        let history = model.recallableMessages
        if history.indices.contains(index), history[index].recallText == model.draft {
            let message = history[index]
            let owner = model.composerDraftKey
            let snippets = message.recall?.snippets ?? []
            if !snippets.isEmpty || message.hasImages || !message.attachmentURLs.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Text("Prior context").dockFont(.metadata)
                        ForEach(snippets) { snippet in
                            VStack(alignment: .leading) {
                                Text(verbatim: String(snippet.body.prefix(160))).lineLimit(2).frame(width: 200)
                                Button("Attach text · " + snippet.title) {
                                    guard model.composerDraftKey == owner, model.draft == message.recallText,
                                        model.messages.contains(where: {
                                            $0.id == message.id && $0.recall?.snippets.contains(snippet) == true
                                        }) else { return }
                                    model.attachChatContext(snippet)
                                }.buttonStyle(.dockSecondary)
                                    .disabled(model.attachedContexts.contains { $0.id == snippet.id })
                            }
                        }
                        ForEach(message.images.indices, id: \.self) { offset in
                            let image = message.images[offset]
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 56, height: 44)
                            Button("Attach image \(offset + 1)") {
                                guard model.composerDraftKey == owner, model.draft == message.recallText,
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
