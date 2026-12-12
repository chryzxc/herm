import Foundation

struct HermIntentTaskInput {
    let title: String
    let body: String
    let board: String?

    init(title: String, body: String, board: String?) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw HermIntentTaskInputError.emptyTitle }
        self.title = title
        self.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let board = board?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.board = board?.isEmpty == true ? nil : board
    }
}

enum HermIntentTaskInputError: LocalizedError {
    case emptyTitle

    var errorDescription: String? { "Enter a task title." }
}
