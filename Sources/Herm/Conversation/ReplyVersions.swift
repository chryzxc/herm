import SwiftUI

/// Only compare completed, stored replies with the same authoritative message UID.
/// No transcript copy goes to disk or survives changing the conversation.
struct ReplyVersions {
    private(set) var saved: [String: [String]] = [:]

    mutating func observe(_ old: ConversationTranscriptSnapshot, _ new: ConversationTranscriptSnapshot) {
        guard old.layoutSessionID == new.layoutSessionID, old.sessionID == new.sessionID,
            old.sessionID != nil, !old.isPreview, !new.isPreview else {
            saved.removeAll()
            return
        }
        for row in new.rows {
            let reply = row.message
            guard reply.role == .hermes, reply.hasBodyText, !reply.isError, reply.systemEvent == nil,
                reply.kanbanNotice == nil, reply.id != new.context.streamingID,
                let previous = old.nearbyMessage(at: row.index), previous.role == .hermes,
                previous.id != old.context.streamingID, previous.hasBodyText, !previous.isError,
                previous.contentRevision != reply.contentRevision,
                let uid = new.context.storedReferences[reply.id]?.uid, !uid.isEmpty,
                old.context.storedReferences[previous.id]?.uid == uid, previous.text != reply.text
            else { continue }
            var versions = saved[uid] ?? [previous.text]
            if versions.last != reply.text { versions.append(reply.text) }
            if versions.count > 6 { versions.remove(at: 1) }
            saved[uid] = versions
        }
    }
}

struct ReplyComparison: View {
    let versions: [String]
    @State private var earlier = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DockModal(title: "Saved reply versions", width: nil) {
            Picker("Compare with latest", selection: $earlier) {
                ForEach(versions.indices.dropLast(), id: \.self) { index in
                    Text(index == 0 ? "Original" : "Earlier version \(index + 1)").tag(index)
                }
            }
            ScrollView {
                HStack(alignment: .top) {
                    if versions.indices.contains(earlier) {
                        Text(verbatim: versions[earlier]).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    Text(verbatim: versions.last ?? "").frame(maxWidth: .infinity, alignment: .leading)
                }.textSelection(.enabled)
            }
        } footer: {
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(.dockSecondary)
        }.frame(width: 620, height: 460)
    }
}
