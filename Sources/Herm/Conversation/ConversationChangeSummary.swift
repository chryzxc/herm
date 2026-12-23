import Foundation

/// A projection of the edit previews Hermes supplied, not a working-tree diff.
enum ConversationChangeSummary {
    struct File: Identifiable, Equatable, Sendable {
        let path: String
        var previews: [String]
        var id: String { path }
    }

    struct Row: Identifiable, Equatable {
        let path: String
        var previews: [String]
        var delivery: String?
        var id: String { path }

        /// Lines in the available previews.
        var lineCounts: (added: Int, removed: Int) {
            var added = 0
            var removed = 0
            for line in previews.lazy.flatMap({ $0.split(separator: "\n", omittingEmptySubsequences: false) }) {
                if line.hasPrefix("+"), !line.hasPrefix("+++") { added += 1 }
                if line.hasPrefix("-"), !line.hasPrefix("---") { removed += 1 }
            }
            return (added, removed)
        }
    }

    static func merge(files: [File], delivered: [String]) -> [Row] {
        var rows = files.map { Row(path: $0.path, previews: $0.previews, delivery: nil) }
        for path in delivered {
            if let index = rows.firstIndex(where: { $0.path == path && $0.delivery == nil }) {
                rows[index].delivery = path
            } else if !rows.contains(where: { $0.delivery == path }) {
                rows.append(Row(path: path, previews: [], delivery: path))
            }
        }
        return rows
    }

    /// Hash once when an immutable message is created. Equality still verifies the exact previews.
    struct Input: Hashable, Sendable {
        let previews: [String]
        private let fingerprint: Int

        init?(_ activity: [ActiveToolCall]) {
            let previews = activity.compactMap { $0.isComplete ? $0.diffPreview : nil }
            guard !previews.isEmpty else { return nil }
            self.previews = previews
            fingerprint = previews.hashValue
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(fingerprint)
        }
    }

    static func turnInput(messages: [ChatMessage], at index: Int, streamingID: UUID?) -> [Input] {
        guard messages.indices.contains(index), messages[index].role == .hermes,
            messages[index].systemEvent == nil, messages[index].kanbanNotice == nil,
            !messages[index].isBotHandoffReply, messages[index].id != streamingID
        else { return [] }
        // An interim reply can be ruled out as soon as the next assistant reply appears.
        // Tool-heavy turns may have hundreds of rows before the next user prompt.
        for next in messages[(index + 1)...] {
            if next.role == .user { break }
            if next.id == streamingID || (next.role == .hermes && next.systemEvent == nil && next.kanbanNotice == nil) {
                return []
            }
        }
        let start = messages[..<index].lastIndex(where: { $0.role == .user }).map { $0 + 1 } ?? 0
        return messages[start...index].compactMap(\.changePreviews)
    }

    static func turnFiles(messages: [ChatMessage], at index: Int, streamingID: UUID?) -> [File] {
        files(for: turnInput(messages: messages, at: index, streamingID: streamingID))
    }

    static func files(in calls: some Sequence<ActiveToolCall>) -> [File] {
        files(for: Input(Array(calls)).map { [$0] } ?? [])
    }

    static func files(for inputs: [Input]) -> [File] {
        var files: [File] = []
        for diff in inputs.lazy.flatMap(\.previews) {
            guard !Task.isCancelled else { return [] }
            var path: String?
            var lines: [String] = []
            func appendSection() {
                guard let path,
                    lines.contains(where: {
                        ($0.hasPrefix("+") && !$0.hasPrefix("+++"))
                            || ($0.hasPrefix("-") && !$0.hasPrefix("---"))
                    })
                else { return }
                let preview = lines.joined(separator: "\n")
                if let index = files.firstIndex(where: { $0.path == path }) {
                    files[index].previews.append(preview)
                } else {
                    files.append(File(path: path, previews: [preview]))
                }
            }
            for line in diff.components(separatedBy: "\n") {
                let parts = line.components(separatedBy: " → ")
                if parts.count == 2, parts[0].hasPrefix("a/"), parts[1].hasPrefix("b/") {
                    appendSection()
                    path = String(parts[1].dropFirst(2))
                    lines = []
                } else if path != nil {
                    lines.append(line)
                }
            }
            appendSection()
        }
        return files
    }
}
