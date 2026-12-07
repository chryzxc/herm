import Foundation

struct SessionTitleContext {
    let command: String?
    let modelInput: String

    init(prompt: String, reply: String) {
        let prompt = TranscriptHistoryPaging.skillInvocationText(prompt) ?? prompt
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingToken =
            request.hasPrefix("/")
            ? SlashCommandTokens.ranges(in: request).first.flatMap {
                $0.location == 0 ? Range($0, in: request) : nil
            } : nil
        command = leadingToken.map { request[$0].dropFirst().lowercased() }
        let task =
            leadingToken.map { request[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) } ?? request
        let replyExcerpt = reply.count <= 1200 ? reply : "\(reply.prefix(600))\n…\n\(reply.suffix(600))"
        let userContext = task.isEmpty ? "" : "User's request: \(String(reflecting: String(task.prefix(600))))\n"
        modelInput = "\(userContext)Assistant's reply: \(String(reflecting: replyExcerpt))"
    }

    func isCommandTitle(_ title: String) -> Bool {
        guard let command else { return false }
        let words = title.lowercased().split { !($0.isLetter || $0.isNumber || "/:_-".contains($0)) }
        if words.starts(with: ["load", "the", "skill"]) { return true }
        if words.count == 1, words.first == Substring(command) { return true }
        if let verb = words.first, ["run", "use", "load", "invoke"].contains(verb),
            words.dropFirst().first == Substring(command)
        {
            return true
        }
        return words.contains { word in
            let name = word.trimmingCharacters(in: CharacterSet(charactersIn: "/:"))
            return (name == command && (word.hasPrefix("/") || name.contains(":")))
                || name.hasPrefix(command + ":")
        }
    }

    func mayReplace(_ storedTitle: String, observedAutomaticTitle: String?) -> Bool {
        storedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (storedTitle == observedAutomaticTitle && isCommandTitle(storedTitle))
    }
}
