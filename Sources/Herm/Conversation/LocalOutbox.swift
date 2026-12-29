import SwiftUI

struct LocalPromptEdit: Identifiable {
    let id: UUID
    let sessionID: String
    let original: String

    init(_ prompt: QueuedPrompt) {
        id = prompt.id
        sessionID = prompt.sessionID
        original = prompt.text
    }
}

extension DockModel {
    func replaceLocalPrompt(_ edit: LocalPromptEdit, text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard queuedPromptSessionID == edit.sessionID, !value.isEmpty,
            let index = queuedPrompts.firstIndex(where: {
                $0.id == edit.id && $0.sessionID == edit.sessionID && $0.text == edit.original
            })
        else { return false }
        var prompt = queuedPrompts[index]
        if let bot = prompt.botRecipient,
            ComposerMentionPresentation.botRelayRequest(in: value, profileIDs: [bot.id]) == nil
        { return false }
        prompt.botMentions = ComposerBotMention.rebasing(prompt.botMentions, from: prompt.text, to: value)
        prompt.text = value
        queuedPrompts[index] = prompt
        return true
    }

    func setLocalPause(_ paused: Bool) {
        guard let owner = queuedPromptSessionID else { return }
        var items = queuedPrompts
        for index in items.indices where items[index].sessionID == owner {
            items[index].isLocallyPaused = paused
        }
        queuedPrompts = items
        if !paused { drainQueuedPromptIfIdle() }
    }
}

struct LocalPromptEditor: View {
    let model: DockModel
    let edit: LocalPromptEdit
    @State private var value = ""
    @State private var conflict = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit queued message").dockFont(.body, weight: .medium)
            TextField("Message", text: $value, axis: .vertical).lineLimit(2...8)
            if conflict {
                Text("This item started, changed, or needs its original recipient. Only the text can be added to your draft.")
                    .dockFont(.metadata).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary)
                Button(conflict ? "Add to draft" : "Save") {
                    guard model.queuedPromptSessionID == edit.sessionID else { return }
                    if conflict {
                        model.draft += (model.draft.isEmpty ? "" : "\n") + value
                    } else if !model.replaceLocalPrompt(edit, text: value) {
                        conflict = true
                        return
                    }
                    dismiss()
                }
                .buttonStyle(.dockPrimary)
                .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 320).padding().dockMenuSurface()
        .onAppear { value = edit.original }
    }
}
