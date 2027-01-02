import SwiftUI

struct ConversationContextPicker: View {
    @ObservedObject var model: DockModel
    @State private var query = ""
    @StateObject private var excerpts = ConversationExcerptModel()
    @State private var selected = Set<Int>()
    @Environment(\.dismiss) private var dismiss
    private var sessions: [HermesSession] {
        model.sessions.filter { query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        DockModal(title: "Attach conversation excerpts", width: nil, contentPadding: 0) {
            DockWorkspaceSplit(
                leading: conversationList, trailing: excerptList,
                initialLeadingWidth: 270, minimumLeadingWidth: 200, minimumTrailingWidth: 300)
        } footer: {
            Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary)
            Spacer()
            Button(attachTitle) {
                guard excerpts.isCurrent(model), let source = excerpts.source else { return }
                let text = selected.sorted().filter { excerpts.messages.indices.contains($0) }.map {
                    excerpts.messages[$0]
                }.joined(separator: "\n\n")
                model.attachedContexts.append(
                    ChatContext(
                        id: UUID().uuidString, title: source.displayTitle,
                        body: "Conversation excerpts from \(source.displayTitle) (\(source.id)):\n"
                            + String(text.prefix(24_000))))
                dismiss()
            }.buttonStyle(.dockPrimary).disabled(selected.isEmpty || excerpts.loading || !excerpts.isCurrent(model))
        }.dockFont(.body).foregroundStyle(Color.dockPrimaryText).frame(width: 750, height: 520)
    }

    private var attachTitle: String {
        switch selected.count {
        case 0: "Attach excerpts"
        case 1: "Attach 1 excerpt"
        default: "Attach \(selected.count) excerpts"
        }
    }

    private var conversationList: some View {
        VStack(spacing: 0) {
            DockSearchField(placeholder: "Find a conversation", text: $query)
                .dockPadding(.horizontal, DockSpacing.page)
                .dockPadding(.vertical, DockSpacing.group)
            if sessions.isEmpty {
                DockEmptyState(
                    title: model.sessions.isEmpty ? "No conversations available" : "No matching conversations",
                    detail: model.sessions.isEmpty ? nil : "Try a different title."
                )
                .dockPadding(DockSpacing.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sessions) { conversationRow($0) }
                    }
                    .dockPadding(.horizontal, DockSpacing.control)
                    .dockPadding(.bottom, DockSpacing.control)
                }
            }
        }
    }

    private func conversationRow(_ session: HermesSession) -> some View {
        let isOpen = excerpts.source?.id == session.id && excerpts.source?.profileID == session.profileID
        return Button {
            load(session)
        } label: {
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                Text(session.displayTitle).dockFont(.body, weight: .medium).lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let updated = session.lastUpdatedAt {
                    Text(updated.formatted(.relative(presentation: .named)))
                        .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                }
            }
            .dockListRow(isHighlighted: isOpen)
        }
        .buttonStyle(.dockHover)
        .help(session.displayTitle)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    @ViewBuilder
    private var excerptList: some View {
        if let source = excerpts.source {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    Text(source.displayTitle).dockFont(.body, weight: .semibold).lineLimit(1)
                    Text(
                        excerpts.partial
                            ? "From the last 500 messages. Only what you select is attached."
                            : "Only the messages you select are attached."
                    )
                    .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                }
                .dockPadding(.horizontal, DockSpacing.page)
                .dockPadding(.vertical, DockSpacing.group)
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                if excerpts.loading {
                    placeholder { DockLoadingState(title: "Loading messages…") }
                } else if let error = excerpts.error {
                    placeholder {
                        DockEmptyState(title: "Messages unavailable", detail: error, icon: .warning) {
                            Button("Retry") { load(source) }.buttonStyle(.dockSecondary)
                        }
                    }
                } else if excerpts.messages.isEmpty {
                    placeholder { DockEmptyState(title: "No messages in this conversation") }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(excerpts.messages.indices, id: \.self) { excerptRow($0) }
                        }
                        .dockPadding(DockSpacing.control)
                    }
                    .id(source.id)
                }
            }
        } else {
            placeholder {
                DockEmptyState(
                    title: "Choose a conversation", detail: "Then select the messages to attach.", icon: .chatCircle)
            }
        }
    }

    private func excerptRow(_ index: Int) -> some View {
        let excerpt = ConversationExcerptPage.display(excerpts.messages[index])
        return Toggle(
            isOn: Binding(
                get: { selected.contains(index) },
                set: { if $0 { selected.insert(index) } else { selected.remove(index) } })
        ) {
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                Text(excerpt.author).dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockMetadataText)
                Text(excerpt.text).dockFont(.body).lineLimit(6).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.dockCheckbox)
        .dockListRow(isHighlighted: selected.contains(index))
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().dockPadding(DockSpacing.page).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load(_ session: HermesSession) {
        selected = []
        excerpts.load(session, owner: model)
    }
}
