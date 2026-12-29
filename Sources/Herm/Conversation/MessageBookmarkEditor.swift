import SwiftUI

struct MessageBookmarkEditor: View {
    let model: DockModel
    let pin: PinnedMessage
    @State private var editing = false
    @State private var label = ""
    @State private var tint: MessagePinRecord.Tint?
    @State private var offset = 0
    @State private var owner: SessionComposerDraft.Key?

    var body: some View {
        Button("Edit") {
            owner = model.composerDraftKey
            label = pin.record.label ?? ""
            tint = pin.record.tint
            offset = pin.record.excerptOffset ?? 0
            editing = true
        }.buttonStyle(.dockSecondary)
            .popover(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Bookmark label", text: $label)
                    Picker("Color", selection: $tint) {
                        Text("None").tag(MessagePinRecord.Tint?.none)
                        ForEach(MessagePinRecord.Tint.allCases, id: \.rawValue) { item in
                            Text(item.rawValue.capitalized).tag(Optional(item))
                        }
                    }
                    if let message = model.messages.first(where: { message in
                        model.storedMessageReferences[message.id].map(pin.matches) == true
                    }) {
                        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(verbatim: String(text.dropFirst(offset).prefix(160))).dockFont(.body)
                        Stepper(
                            "Excerpt starts at \(offset + 1)", value: $offset, in: 0...max(0, text.count - 1), step: 40)
                    }
                    HStack {
                        Button("Cancel") { editing = false }.buttonStyle(.dockSecondary)
                        Button("Save") {
                            guard owner == model.composerDraftKey,
                                model.pinnedMessages.contains(where: { $0.record == pin.record })
                            else { return }
                            var record = pin.record
                            let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
                            record.label = name.isEmpty ? nil : String(name.prefix(64))
                            record.tint = tint
                            record.excerptOffset = offset == 0 ? nil : offset
                            model.setMessagePinned(record, pinned: true)
                            editing = false
                        }.buttonStyle(.dockPrimary)
                    }
                }.frame(width: 280).padding().dockMenuSurface()
            }
    }
}
