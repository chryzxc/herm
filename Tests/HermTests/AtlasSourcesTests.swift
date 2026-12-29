import XCTest

@testable import Herm

final class AtlasSourcesTests: XCTestCase {
    private func session(_ id: String, profile: String = "sample") -> HermesSession {
        HermesSession(
            id: id, profileID: profile, title: "Same title", preview: "", startedAt: nil,
            messageCount: 1, source: "branch")
    }

    @MainActor
    func testOnlyRecordedParentAndChildInTheSameScopeConnect() {
        let gateway = UUID().uuidString
        AtlasBranch.record(gateway: gateway, profile: "sample", parent: "base", child: "copy", row: 8, count: 2)
        var sources = AtlasSources()
        let child = sources.chat(session("copy"), gateway: gateway)
        _ = sources.chat(session("base", profile: "other"), gateway: gateway)
        XCTAssertTrue(sources.board.edges.isEmpty)
        let parent = sources.chat(session("base"), gateway: gateway)
        XCTAssertEqual(sources.board.edges.first?.from, parent)
        XCTAssertEqual(sources.board.edges.first?.to, child)
        XCTAssertEqual(sources.board.edges.first?.detail, "From message #8")
        var other = AtlasSources()
        _ = other.chat(session("base"), gateway: "elsewhere")
        _ = other.chat(session("copy"), gateway: "elsewhere")
        XCTAssertTrue(other.board.edges.isEmpty)
    }

    @MainActor
    func testOutputIsNotDuplicatedAndDoesNotClaimFileImmutability() {
        let chat = session("base")
        let record = ArtifactRecord(
            value: "/workspace/report.md", sessionID: chat.id, sessionTitle: chat.title,
            timestamp: Date(timeIntervalSince1970: 0), profileID: chat.profileID)
        var sources = AtlasSources()
        let id = sources.output(record, session: chat, gateway: "local")
        XCTAssertEqual(sources.output(record, session: chat, gateway: "local"), id)
        sources.board.selection = [id]
        XCTAssertEqual(sources.board.cards.count, 2)
        XCTAssertTrue(sources.board.context.contains("Live reference"))
        XCTAssertTrue(sources.board.context.contains(record.value))
        sources.remove(id)
        XCTAssertTrue(sources.outputs.isEmpty)
        XCTAssertTrue(sources.board.edges.isEmpty)
    }

    @MainActor
    func testAnswerPageSkipsToolAndUserMessages() async throws {
        let response: [String: Any] = [
            "data": [
                ["role": "tool", "row_id": 1, "content": "result"],
                ["role": "user", "row_id": 2, "content": "question"],
                ["role": "assistant", "row_id": 3, "content": "answer"],
            ],
            "pagination": ["limit": 3],
        ]
        let page = try await AtlasAnswer.page(response)
        XCTAssertEqual(page.answers.map(\.id), [3])
        XCTAssertEqual(page.advance, 3)
    }
}
