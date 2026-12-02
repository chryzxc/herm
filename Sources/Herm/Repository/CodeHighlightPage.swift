import Foundation

/// Keeps the tokenizer's precedence, including strings and comments that cross page boundaries.
struct CodeHighlightPage: Equatable, Sendable {
    static let length = 4_096
    let range: NSRange
    var tokens: [(NSRange, CodeToken)] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && lhs.tokens.elementsEqual(rhs.tokens) { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    static func pages(length: Int, tokens: [(NSRange, CodeToken)]) -> [Self] {
        var pages = stride(from: 0, to: length, by: Self.length).map { start in
            Self(range: NSRange(location: start, length: min(Self.length, length - start)))
        }
        for (range, token) in tokens where range.length > 0 {
            if Task.isCancelled { return [] }
            let first = range.location / Self.length
            let last = (NSMaxRange(range) - 1) / Self.length
            for index in first...last where pages.indices.contains(index) {
                let clipped = NSIntersectionRange(pages[index].range, range)
                pages[index].tokens.append((clipped, token))
            }
        }
        return pages
    }
}
