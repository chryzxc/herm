import AppKit
import Combine
import Testing

@testable import Herm

@MainActor
struct ExternalTranscriptTailTests {
    @Test func toolOnlyUpdatesRefreshTheOpenInspectorOnce() async throws {
        let model = DockModel(initialSessionID: "fixture", loadArchives: false, rpcClient: ExternalReadClient())
        defer { model.shutdown() }
        let live = ChatMessage(role: .hermes, text: "")
        model.messages = [live]
        model.streamingMessageID = live.id
        let call = ActiveToolCall(
            id: "external", name: "terminal", input: "", context: "", startedAt: .now, isComplete: false)
        let tail = RestoredTranscript(messages: [], trailingActivity: [call])
        let initial = model.activityPresentationRevision
        let messages = model.messagesRevision
        for _ in 0..<2 {
            let prepared = ExternalTranscriptTail.prepare(
                current: model.messages, previousRows: [:], restored: tail, references: [:],
                liveActivity: model.streamingTurnActivity, liveID: live.id)
            #expect(model.applyExternalTail(prepared, ifCurrent: model.externalTailVersion))
            await model.activityPresentationTask?.value
        }
        #expect(model.messagesRevision == messages)
        #expect(model.streamingTurnActivity.map(\.id) == ["external"])
        #expect(model.activityPresentationRevision == initial + 1)
    }

    @Test func longConcurrentTranscriptsPublishOneReferencePatchPerSession() throws {
        let models = (0..<3).map {
            DockModel(initialSessionID: "chat-\($0)", loadArchives: false, rpcClient: ExternalReadClient())
        }
        defer { for model in models { model.shutdown() } }
        for model in models {
            let history = (0..<2_200).map { ChatMessage(role: .user, text: "Message \($0)") }
            let live = ChatMessage(role: .hermes, text: "")
            model.messages = history + [live]
            model.replaceTranscriptRowIDs(Dictionary(uniqueKeysWithValues: zip(1...history.count, history.map(\.id))))
        }
        var publications: [Int: [[UUID: StoredMessageReference]]] = [:]
        let observations = models.enumerated().map { index, model in
            model.$storedMessageReferences.dropFirst().sink { publications[index, default: []].append($0) }
        }
        defer { for observation in observations { observation.cancel() } }
        for (index, model) in models.enumerated() {
            let olderIDs = model.messages.dropLast().map(\.id)
            let live = try #require(model.messages.last)
            let reply = ChatMessage(role: .hermes, text: "Final reply")
            let tail = Array(model.messages.dropLast().suffix(119)) + [reply]
            let rows = Dictionary(uniqueKeysWithValues: zip(2_082...2_201, tail.map(\.id)))
            let references = Dictionary(
                uniqueKeysWithValues: rows.map {
                    ($0.value, StoredMessageReference(rowID: $0.key, uid: "session-\(index)-\($0.key)"))
                })
            let prepared = ExternalTranscriptTail.prepare(
                current: model.messages, previousRows: model.transcriptMessageIDsByRowID,
                restored: .init(messages: tail, rowIDs: rows), references: references, liveActivity: [], liveID: live.id
            )
            try #require(prepared.merge != nil)
            for _ in 0..<2 {
                #expect(model.applyExternalTail(prepared, ifCurrent: model.externalTailVersion))
            }
            #expect(publications[index] == [references])
            #expect(model.messages.prefix(2_200).map(\.id) == olderIDs)
            #expect(model.messages[2_200].text == "Final reply")
            #expect(model.messages.last?.id == live.id)
        }
    }

    enum TurnUpdate: CaseIterable { case message, tool, reply }

    @Test(arguments: TurnUpdate.allCases)
    func preparedTailCannotOverwriteNewTurnContent(update: TurnUpdate) {
        let model = DockModel(initialSessionID: "fixture", loadArchives: false, rpcClient: ExternalReadClient())
        defer { model.shutdown() }
        let prompt = ChatMessage(role: .user, text: "Prompt")
        let live = ChatMessage(role: .hermes, text: "")
        model.messages = [prompt, live]
        model.streamingMessageID = live.id
        model.replaceTranscriptRowIDs([1: prompt.id])
        let version = model.externalTailVersion
        let reply = ChatMessage(role: .hermes, text: "Saved reply")
        let prepared = ExternalTranscriptTail.prepare(
            current: model.messages, previousRows: model.transcriptMessageIDsByRowID,
            restored: .init(messages: [reply], rowIDs: [2: reply.id]), references: [:], liveActivity: [],
            liveID: live.id)
        #expect(prepared.merge != nil)
        switch update {
        case .tool:
            model.recordTurnActivity(
                ActiveToolCall(
                    id: "new-tool", name: "terminal", input: "", context: "", startedAt: .now, isComplete: false))
        case .message:
            model.messages.append(ChatMessage(role: .user, text: "New local message"))
        case .reply:
            model.streamingMessageBuffer += "New reply text"
        }
        #expect(!model.applyExternalTail(prepared, ifCurrent: version))
        #expect(!model.messages.contains { $0.id == reply.id })
        #expect(model.transcriptMessageIDsByRowID[2] == nil)
    }

    @Test func simultaneousWindowsShareASessionReadButOtherProfilesDoNot() async throws {
        let client = ExternalReadClient()
        let pool = ExternalTranscriptReads()
        let path = "/api/sessions/chat/messages?profile=one"
        let first = Task { try await pool.fetch(path, client: client)["read"] as? Int }
        let second = Task { try await pool.fetch(path, client: client)["read"] as? Int }
        let results = try await [first.value, second.value]
        #expect(results == [1, 1])
        #expect(client.paths == [path])
        let otherProfile = "/api/sessions/chat/messages?profile=two"
        let other = try await pool.fetch(otherProfile, client: client)
        #expect(other["read"] as? Int == 2)
    }

    @Test func refreshKeepsOlderRowsAndImagesWhenAppendingANewReply() throws {
        let old = (1...800).map { ChatMessage(role: .user, text: "Message \($0)") }
        let image = NSImage(size: NSSize(width: 1, height: 1))
        let last = old[799].attachingImages([image])
        let live = ChatMessage(role: .hermes, text: "")
        let reply = ChatMessage(role: .hermes, text: "Finished")
        let current = Array(old.dropLast()) + [last, live]
        let recent = Array(old.suffix(20)) + [reply]
        let previousRows = Dictionary(uniqueKeysWithValues: zip(1...800, old.map(\.id)))
        let tailRows = Dictionary(uniqueKeysWithValues: zip(781...801, recent.map(\.id)))
        let result = ExternalTranscriptTail.merge(
            current: current, previousRows: previousRows, tail: recent, tailRows: tailRows, liveID: live.id)
        let merge = try #require(result)
        #expect(merge.messages.count == 802)
        #expect(Array(merge.messages.prefix(800).map(\.id)) == old.map(\.id))
        #expect(merge.messages[799].images.first === image)
        #expect(merge.messages[800].id == reply.id)
        #expect(merge.messages.last?.id == live.id)
        #expect(merge.inserted == [reply.id])
    }

    @Test func tailRereadDoesNotShiftTheOlderPageCursor() throws {
        var previous = TranscriptHistoryCursor(storageSessionID: "chat", profileID: nil)
        previous.nextOffset = 800
        previous.seenRowIDs = Set(1...800)
        var tail = TranscriptHistoryCursor(storageSessionID: "chat", profileID: nil)
        tail.nextOffset = 120
        tail.seenRowIDs = Set(686...805)
        let merged = try #require(ExternalTranscriptTail.cursor(keeping: previous, observing: tail))
        #expect(merged.nextOffset == 800)
        #expect(merged.hasMore)
        #expect(merged.seenRowIDs == Set(1...805))
    }

    @Test func legacyTailRequiresAnUnambiguousOverlap() throws {
        let earlier = ChatMessage(role: .hermes, text: "Old reply")
        let prompt = ChatMessage(role: .user, text: "Question")
        let reparsed = ChatMessage(role: .user, text: prompt.text)
        let reply = ChatMessage(role: .hermes, text: "New reply")
        let live = ChatMessage(role: .hermes, text: "")
        let merge = try #require(
            ExternalTranscriptTail.merge(
                current: [earlier, prompt, live], previousRows: [:], tail: [reparsed, reply], tailRows: [:],
                liveID: live.id
            ))
        #expect(merge.messages.map(\.id) == [earlier.id, prompt.id, reply.id, live.id])
        #expect(
            ExternalTranscriptTail.merge(
                current: [earlier, prompt, live], previousRows: [:], tail: [reparsed, reparsed, reply], tailRows: [:],
                liveID: live.id
            ) == nil)
    }
}

@MainActor
private final class ExternalReadClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var paths: [String] = []

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        paths.append(path)
        let read = paths.count
        await Task.yield()
        return ["read": read]
    }
}
