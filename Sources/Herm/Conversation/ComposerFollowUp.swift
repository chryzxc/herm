import Foundation

struct ComposerFollowUp {
    struct Context: Equatable, Sendable {
        struct Message: Equatable, Sendable {
            let isUser: Bool
            let text: String
        }

        let messages: [Message]
    }

    struct Request: Equatable {
        let owner: SessionComposerDraft.Key
        let context: Context
    }

    let request: Request
    let text: String

    static func context(in messages: [ChatMessage]) -> Context? {
        let recent = messages.suffix(16).filter {
            $0.systemEvent == nil && $0.kanbanNotice == nil
                && ($0.hasBodyText || $0.isError || $0.hasImages || !$0.attachmentURLs.isEmpty)
        }
        guard let replyIndex = recent.indices.last,
            let requestIndex = recent.lastIndex(where: { $0.role == .user })
        else { return nil }
        let reply = recent[replyIndex]
        let request = recent[requestIndex]
        guard reply.role == .hermes, reply.hasBodyText, !reply.isError,
            !reply.isBotHandoffReply,
            request.hasBodyText, !request.isError
        else { return nil }

        let background = recent.indices.dropLast().filter { index in
            let message = recent[index]
            return index != requestIndex && message.hasBodyText && !message.isError && !message.isBotHandoffReply
        }
        // Keep examples of the user's wording even after a run of assistant progress messages.
        let earlierRequests = background.filter { recent[$0].role == .user }.suffix(2)
        let remaining = background.filter { !earlierRequests.contains($0) }.suffix(6 - earlierRequests.count)
        let indices = (Array(earlierRequests) + remaining + [requestIndex, replyIndex]).sorted()
        return Context(
            messages: indices.map { index in
                let message = recent[index]
                let text: String
                switch index {
                case replyIndex: text = excerpt(message.text, head: 350, tail: 850)
                case requestIndex: text = excerpt(message.text, head: 350, tail: 250)
                default: text = excerpt(message.text, head: 80, tail: 240)
                }
                return Context.Message(isUser: message.role == .user, text: text)
            })
    }

    private static func excerpt(_ text: String, head: Int, tail: Int) -> String {
        let prefix = text.prefix(head + tail + 1)
        guard prefix.count > head + tail else { return String(prefix) }
        return "\(prefix.prefix(head))\n…\n\(text.suffix(tail))"
    }
}
