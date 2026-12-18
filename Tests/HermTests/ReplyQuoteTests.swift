import Testing

@testable import Herm

struct ReplyQuoteTests {
    @Test func selectedTextKeepsCodeAndDoesNotTruncate() throws {
        let code = String(repeating: "`x` ", count: 55) + "end"
        let quote = ReplyQuote(author: "Herm", text: "start\n" + code, isSelection: true)
        let (parsed, body) = try #require(ReplyQuote.split(quote.composing("question")))
        #expect(parsed.snippet == "start " + code)
        #expect(body == "question")
    }

    @Test func roundTripsThroughMessageText() throws {
        let quote = ReplyQuote(author: "Rook", text: "line one\nline two: with colon")
        let (parsed, body) = try #require(ReplyQuote.split(quote.composing("my reply\nsecond line")))
        #expect(parsed == quote)
        #expect(body == "my reply\nsecond line")
    }

    @Test func plainAndUserTypedQuotesAreNotReplies() {
        #expect(ReplyQuote.split("hello") == nil)
        #expect(ReplyQuote.split("> just a markdown quote\n\nhi") == nil)
    }

    @Test func longSnippetsAreTruncated() {
        #expect(ReplyQuote(author: "A", text: String(repeating: "x", count: 500)).snippet.count == 141)
    }
}
