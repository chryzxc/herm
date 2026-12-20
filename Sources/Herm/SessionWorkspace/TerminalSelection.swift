import Foundation

/// A snapshot of the user's selection, never the surrounding scrollback.
struct TerminalSelection {
    let title: String
    let body: String

    init?(_ text: String, start: Int, end: Int, directory: String?) {
        let bytes = text.utf8
        var cut = bytes.prefix(32 * 1024).endIndex
        while cut.samePosition(in: text.unicodeScalars) == nil { cut = bytes.index(before: cut) }
        let content = String(decoding: bytes[..<cut], as: UTF8.self)
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        title = start == end ? "Terminal line \(start)" : "Terminal lines \(min(start, end))–\(max(start, end))"
        let folder = directory.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent } ?? "Home"
        // A code fence in shell output must not end the excerpt early.
        let longestRun = content.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        body =
            "\(title) (\(folder))\n\(fence)\n\(content)\n\(fence)"
            + (cut == bytes.endIndex ? "" : "\nExcerpt truncated at 32 KiB.")
    }

    static func webURL(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return nil }
        return WorkspaceAction.webURL(value)
    }
}
