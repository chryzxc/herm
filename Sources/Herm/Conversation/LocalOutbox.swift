import SwiftUI

struct LocalPromptEdit: Identifiable {
    let id: UUID
    let sessionID: String
    let profileID: String?
    let original: String

    init(_ prompt: QueuedPrompt) {
        id = prompt.id
        sessionID = prompt.sessionID
        profileID = prompt.profileID
        original = prompt.text
    }
}

extension DockModel {
    func ownsLocalPrompt(session: String, profile: String?) -> Bool {
        session == queuedPromptSessionID
            && (Self.normalizedProfileID(profile) ?? "default")
                == (Self.normalizedProfileID(sessionProfileID ?? profileScopeID) ?? "default")
    }

    func replaceLocalPrompt(_ edit: LocalPromptEdit, text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ownsLocalPrompt(session: edit.sessionID, profile: edit.profileID), !value.isEmpty,
            let index = queuedPrompts.firstIndex(where: {
                $0.id == edit.id && $0.sessionID == edit.sessionID && $0.text == edit.original
            })
        else { return false }
        var prompt = queuedPrompts[index]
        if let bot = prompt.botRecipient,
            ComposerMentionPresentation.botRelayRequest(in: value, profileIDs: [bot.id]) == nil
        {
            return false
        }
        prompt.botMentions = ComposerBotMention.updating(prompt.botMentions, from: prompt.text, to: value)
        prompt.text = value
        queuedPrompts[index] = prompt
        return true
    }

    func setLocalPause(_ paused: Bool) {
        var items = queuedPrompts
        for index in items.indices
        where ownsLocalPrompt(session: items[index].sessionID, profile: items[index].profileID) {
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
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit queued message").dockFont(.body, weight: .medium)
            TextField("Message", text: $value, axis: .vertical).lineLimit(2...8)
            if conflict {
                Text(
                    saveFailed
                        ? "Could not save a new draft. Copy your text before closing."
                        : "This item started, changed, or needs its original recipient. Save the text separately in Quick Drafts."
                )
                .dockFont(.metadata).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary)
                Button(conflict ? "Save new draft" : "Save") {
                    guard model.ownsLocalPrompt(session: edit.sessionID, profile: edit.profileID) else {
                        conflict = true
                        saveFailed = true
                        return
                    }
                    if conflict {
                        let destination = QuickDestination(
                            profileID: edit.profileID, sessionID: edit.sessionID,
                            title: model.currentSessionTitle ?? "Session", gatewayID: model.secondaryGatewaySettings?.id
                        )
                        let draft = QuickDraftRecord(destination: destination, text: value)
                        QuickDraftStore.shared.save(draft)
                        guard QuickDraftStore.shared.records.contains(where: { $0.id == draft.id }) else {
                            saveFailed = true
                            return
                        }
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
