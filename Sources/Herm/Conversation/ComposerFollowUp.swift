import Foundation

struct ComposerFollowUp {
    struct Context: Equatable, Sendable {
        struct Message: Equatable, Sendable {
            let isUser: Bool
            let text: String
        }

        let replyID: String
        let messages: [Message]
    }

    enum Owner: Hashable {
        case session(SessionComposerDraft.Key)
        case group(store: ObjectIdentifier, generation: Int, room: String, thread: String)
    }

    struct Request: Equatable {
        let owner: Owner
        let context: Context
    }

    struct History {
        private var last: [Owner: (reply: String, words: String)] = [:]

        mutating func shouldOffer(_ text: String, for request: Request) -> Bool {
            let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
            if let previous = last[request.owner], previous.words == words {
                return previous.reply == request.context.replyID
            }
            last[request.owner] = (request.context.replyID, words)
            return true
        }
    }

    let request: Request
    let text: String

    static func context(in messages: [ChatMessage]) -> Context? {
        let recent = messages.suffix(16).compactMap { message -> TranscriptMessage? in
            guard message.systemEvent == nil, message.kanbanNotice == nil,
                message.hasBodyText || message.isError || message.hasImages || !message.attachmentURLs.isEmpty
            else { return nil }
            return .init(
                id: message.id.uuidString, isUser: message.role == .user, text: message.text,
                usable: (message.role == .user || message.role == .hermes) && message.hasBodyText
                    && !message.isError && !message.isBotHandoffReply)
        }
        return context(from: recent)
    }

    static func groupContext(in events: [GroupRoomEvent], thread: String) -> Context? {
        let recent = events.suffix(32).compactMap { event -> TranscriptMessage? in
            guard (event.threadID ?? GroupChatStore.mainThreadID) == thread else { return nil }
            switch event.kind {
            case .user, .member:
                return .init(
                    id: event.id, isUser: event.kind == .user, text: event.text,
                    usable: !event.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .failed, .started:
                return .init(id: event.id, isUser: false, text: "", usable: false)
            case .notice:
                return nil
            }
        }
        return context(from: Array(recent.suffix(16)))
    }

    private struct TranscriptMessage {
        let id: String
        let isUser: Bool
        let text: String
        let usable: Bool
    }

    private static func context(from recent: [TranscriptMessage]) -> Context? {
        guard let replyIndex = recent.indices.last,
            let requestIndex = recent.lastIndex(where: { $0.isUser })
        else { return nil }
        let reply = recent[replyIndex]
        let request = recent[requestIndex]
        guard !reply.isUser, reply.usable, request.usable else { return nil }

        let background = recent.indices.dropLast().filter { index in
            let message = recent[index]
            return index != requestIndex && message.usable
        }
        // Keep examples of the user's wording even after a run of assistant progress messages.
        let earlierRequests = background.filter { recent[$0].isUser }.suffix(2)
        let remaining = background.filter { !earlierRequests.contains($0) }.suffix(6 - earlierRequests.count)
        let indices = (Array(earlierRequests) + remaining + [requestIndex, replyIndex]).sorted()
        return Context(
            replyID: reply.id,
            messages: indices.map { index in
                let message = recent[index]
                let text: String
                switch index {
                case replyIndex: text = excerpt(message.text, head: 350, tail: 850)
                case requestIndex: text = excerpt(message.text, head: 350, tail: 250)
                default: text = excerpt(message.text, head: 80, tail: 240)
                }
                return Context.Message(isUser: message.isUser, text: text)
            })
    }

    private static func excerpt(_ text: String, head: Int, tail: Int) -> String {
        let prefix = text.prefix(head + tail + 1)
        guard prefix.count > head + tail else { return String(prefix) }
        return "\(prefix.prefix(head))\n…\n\(text.suffix(tail))"
    }
}
