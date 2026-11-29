import Foundation

struct ComposerFollowUp {
    struct Exchange: Equatable, Sendable {
        let userRequest: String
        let assistantReply: String
    }

    struct Request: Equatable {
        let owner: SessionComposerDraft.Key
        let exchange: Exchange
    }

    let request: Request
    let text: String

    static func exchange(in messages: [ChatMessage]) -> Exchange? {
        let recent = messages.suffix(16).filter {
            $0.systemEvent == nil && $0.kanbanNotice == nil
                && ($0.hasBodyText || $0.isError || $0.hasImages || !$0.attachmentURLs.isEmpty)
        }
        guard let reply = recent.last, reply.role == .hermes, reply.hasBodyText, !reply.isError,
            !reply.isBotHandoffReply,
            let request = recent.last(where: { $0.role == .user }), request.hasBodyText, !request.isError
        else { return nil }

        return Exchange(
            userRequest: excerpt(request.text, head: 350, tail: 250),
            assistantReply: excerpt(reply.text, head: 350, tail: 850))
    }

    private static func excerpt(_ text: String, head: Int, tail: Int) -> String {
        let prefix = text.prefix(head + tail + 1)
        guard prefix.count > head + tail else { return String(prefix) }
        return "\(prefix.prefix(head))\n…\n\(text.suffix(tail))"
    }
}
