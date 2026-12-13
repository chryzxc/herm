import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionUnreadRepliesTests {
    @Test func canonicalChatBaselineSurvivesFullProfileBaseline() {
        let suite = "SessionUnreadRepliesTests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            Issue.record("Could not create isolated defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SidebarSessionSeenStore(defaults: defaults)
        let first = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        store.baselineCanonicalChat(profileID: "bot", sessionID: "main", updatedAt: first)
        store.baselineCanonicalChat(profileID: "bot", sessionID: "main", updatedAt: later)
        #expect(store.seenAt(profileID: "bot", sessionID: "main") == first)
        #expect(!store.isBaselined(profileID: "bot"))
        let chat = HermesSession(
            id: "main", profileID: "bot", title: "Main", preview: "", startedAt: nil, updatedAt: later,
            messageCount: 0, source: "test")
        store.baseline(profileID: "bot", sessions: [chat])
        #expect(store.seenAt(profileID: "bot", sessionID: "main") == first)
        #expect(store.isBaselined(profileID: "bot"))
    }

    private final class Client: HermesRPCClientProtocol {
        var onEvent: ((String, [String: Any]) -> Void)?
        var rows: [[String: Any]] = []
        var paths: [String] = []
        var fails = false

        func connect() async throws {}
        func close() {}
        func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
            Issue.record("Unread counts must never resume or mutate sessions")
            return [:]
        }

        func fetchHTTP(_ path: String) async throws -> [String: Any] {
            paths.append(path)
            if fails { throw URLError(.cannotConnectToHost) }
            let query = URLComponents(string: path)?.queryItems ?? []
            let offset = Int(query.first { $0.name == "offset" }?.value ?? "0") ?? 0
            let limit = Int(query.first { $0.name == "limit" }?.value ?? "500") ?? 500
            let upper = max(0, rows.count - offset)
            let lower = max(0, upper - limit)
            let page = Array(rows[lower..<upper])
            return ["messages": page, "pagination": ["returned": page.count]]
        }
    }

    private func session() -> HermesSession {
        HermesSession(id: "stored-session", title: "Chat", preview: "", startedAt: nil, messageCount: 0, source: "test")
    }

    private func row(_ id: Int, role: String, text: String, timestamp: Double) -> [String: Any] {
        ["id": id, "role": role, "content": text, "timestamp": timestamp]
    }

    @Test func storedFailureProjectsWithoutCountingAReply() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "user", text: "Question", timestamp: 101),
            row(2, role: "system", text: "Failed turn", timestamp: 102),
        ]
        client.rows[1]["display_kind"] = "failed_turn"
        let projection = try await SessionUnreadReplies(client: client).project(
            session: session(), profileID: "bot", after: Date(timeIntervalSince1970: 100))
        #expect(projection.hasUnseenFailedTurn)
        #expect(projection.count == 0)
        #expect(projection.firstRowID == nil)
    }

    @Test func failureAndReplyRemainIndependent() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "Reply", timestamp: 101),
            row(2, role: "system", text: "Failed turn", timestamp: 102),
        ]
        client.rows[1]["display_kind"] = "failed_turn"
        let projection = try await SessionUnreadReplies(client: client).project(
            session: session(), profileID: "bot", after: Date(timeIntervalSince1970: 100))
        #expect(projection.hasUnseenFailedTurn)
        #expect(projection.count == 1)
        #expect(projection.firstRowID == 1)
    }

    @Test func rewrittenFailureTailIsRevalidated() async throws {
        let client = Client()
        client.rows = [row(1, role: "system", text: "Failure", timestamp: 102)]
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seen = Date(timeIntervalSince1970: 100)
        let before = try await replies.project(session: session(), profileID: "bot", after: seen)
        #expect(!before.hasUnseenFailedTurn)
        client.rows[0]["display_kind"] = "failed_turn"
        now = now.addingTimeInterval(16)
        let after = try await replies.project(session: session(), profileID: "bot", after: seen)
        #expect(after.hasUnseenFailedTurn)
        #expect(client.paths.count == 3)
    }

    @Test func storedHistoryAndLiveMessagesUseTheSameResponsePolicy() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "Already read", timestamp: 100),
            row(2, role: "user", text: "Question", timestamp: 101),
            row(3, role: "assistant", text: "", timestamp: 102),
            row(4, role: "tool", text: "Tool result", timestamp: 103),
            row(5, role: "system", text: "Activity", timestamp: 104),
            row(6, role: "assistant", text: "First reply", timestamp: 105),
            row(7, role: "assistant", text: "Second reply", timestamp: 106),
        ]
        var hidden = row(8, role: "assistant", text: "Hidden scaffolding", timestamp: 107)
        hidden["display_kind"] = "hidden"
        client.rows.append(hidden)
        let count = try await SessionUnreadReplies(client: client).count(
            session: session(), profileID: "other-bot", after: Date(timeIntervalSince1970: 100))
        #expect(count == 2)
        #expect(client.paths.count == 1)
        #expect(client.paths[0].contains("profile=other-bot"))
    }

    @Test func toolHeavyHistoryPagesDoNotHideAnUnreadReply() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "Unread reply", timestamp: 101)]
        client.rows += (2...502).map { row($0, role: "tool", text: "Activity", timestamp: 102) }
        let count = try await SessionUnreadReplies(client: client).count(
            session: session(), profileID: nil, after: Date(timeIntervalSince1970: 100))
        #expect(count == 1)
        #expect(client.paths.count == 2)
    }

    @Test(arguments: [true, false])
    func deepUnreadHistoryPublishesTheCountAndContinuesFindingOlderFailures(hasReply: Bool) async throws {
        let client = Client()
        client.rows = (1...4_500).map { row($0, role: "assistant", text: "Reply", timestamp: Double($0)) }
        let prompt = hasReply ? 4_499 : 4_500
        client.rows[prompt - 1] = row(prompt, role: "user", text: "Latest question", timestamp: Double(prompt))
        client.rows[2_989] = row(2_990, role: "system", text: "Failed turn", timestamp: 2_990)
        client.rows[2_989]["display_kind"] = "failed_turn"
        var now = Date(timeIntervalSince1970: 5_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seen = Date(timeIntervalSince1970: 10)
        let chat = session(updatedAt: 10)
        let first = try await replies.projectBadge(session: chat, profileID: "worker", after: seen)
        #expect(first.projection.count == (hasReply ? 1 : 0))
        #expect(first.projection.firstRowID == (hasReply ? 4_500 : nil))
        #expect(!first.projection.hasUnseenFailedTurn)
        #expect(first.refreshAfter == .seconds(15))
        #expect(client.paths.count == 1)
        for _ in 0..<3 {
            now = now.addingTimeInterval(15)
            _ = try await replies.projectBadge(session: chat, profileID: "worker", after: seen)
        }
        let completed = try await replies.projectBadge(session: chat, profileID: "worker", after: seen)
        #expect(completed.projection.count == first.projection.count)
        #expect(completed.projection.firstRowID == first.projection.firstRowID)
        #expect(completed.projection.hasUnseenFailedTurn)
        #expect(client.paths.count == 7)
        #expect(client.paths.allSatisfy { $0.contains("inline_images=false") })
    }

    @Test func imageOnlyUnreadRowsCountWithAndWithoutCompactImageProjection() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "user", text: "Question", timestamp: 101),
            row(2, role: "assistant", text: "[image]", timestamp: 102),
            [
                "id": 3, "role": "assistant", "timestamp": 103,
                "content": [["type": "image_url", "image_url": ["url": "data:image/png;base64,AA=="]]],
            ],
        ]
        let result = try await SessionUnreadReplies(client: client).project(
            session: session(), profileID: "worker", after: Date(timeIntervalSince1970: 100))
        #expect(result.count == 2 && result.firstRowID == 2)
        #expect(client.paths.count == 1 && client.paths[0].contains("inline_images=false"))
    }

    @Test func repeatedUnprovenUnreadBoundaryBacksOffUntilMetadataChanges() async {
        let client = Client()
        client.rows = (1...4_001).map { row($0, role: "assistant", text: "Reply", timestamp: Double($0)) }
        let replies = SessionUnreadReplies(client: client)
        for _ in 0..<2 {
            await #expect(throws: (any Error).self) {
                try await replies.count(session: session(updatedAt: 5_000), profileID: "worker", after: .distantPast)
            }
        }
        #expect(client.paths.count == 8)
        client.rows[3_999] = row(4_000, role: "user", text: "New prompt", timestamp: 4_000)
        let next = try? await replies.count(
            session: session(updatedAt: 5_001), profileID: "worker", after: .distantPast)
        #expect(next == 1 && client.paths.count == 9)
    }

    @Test func activityWithoutAnAIReplyHasNoUnreadMessages() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "user", text: "Question", timestamp: 101),
            row(2, role: "assistant", text: "", timestamp: 102),
            row(3, role: "tool", text: "Tool result", timestamp: 103),
            row(4, role: "system", text: "Completed activity", timestamp: 104),
        ]
        let count = try await SessionUnreadReplies(client: client).count(
            session: session(), profileID: nil, after: Date(timeIntervalSince1970: 100))
        #expect(count == 0)
    }

    private func session(updatedAt: Double) -> HermesSession {
        HermesSession(
            id: "stored-session", profileID: "bot", title: "Chat", preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: updatedAt), messageCount: 1, source: "test")
    }

    @Test func unchangedHistoryIsRevalidatedWithOneRowInsteadOfReread() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "Unread reply", timestamp: 102)]
        client.rows += (2...600).map { row($0, role: "tool", text: "Activity", timestamp: 103) }
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seenAt = Date(timeIntervalSince1970: 100)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 1)
        let fullRead = client.paths.count
        #expect(fullRead == 2)

        // A running session bumps its timestamp, and the badge refresh tick
        // arrives after the short cache window; neither added a row.
        #expect(try await replies.count(session: session(updatedAt: 201), profileID: "bot", after: seenAt) == 1)
        now = now.addingTimeInterval(16)
        #expect(try await replies.count(session: session(updatedAt: 201), profileID: "bot", after: seenAt) == 1)
        let probes = client.paths.dropFirst(fullRead)
        #expect(probes.count == 2)
        #expect(probes.allSatisfy { $0.contains("limit=1&") })
    }

    @Test func aNewRowAfterTheCachedReadIsCounted() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "First reply", timestamp: 102)]
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seenAt = Date(timeIntervalSince1970: 100)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 1)

        // The session timestamp has not caught up yet, so only the probe can
        // notice the reply.
        client.rows.append(row(2, role: "assistant", text: "Second reply", timestamp: 103))
        now = now.addingTimeInterval(16)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 2)
    }

    @Test func aNewestRowRewrittenInPlaceIsReread() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "First reply", timestamp: 102),
            row(2, role: "assistant", text: "", timestamp: 103),
        ]
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seenAt = Date(timeIntervalSince1970: 100)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 1)

        // The streamed row is finalized under the same id and timestamp.
        client.rows[1] = row(2, role: "assistant", text: "Second reply", timestamp: 103)
        now = now.addingTimeInterval(16)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 2)
    }

    @Test func olderRowsRewrittenInPlaceAreCaughtByThePeriodicFullRead() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "", timestamp: 102),
            row(2, role: "tool", text: "Activity", timestamp: 103),
        ]
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seenAt = Date(timeIntervalSince1970: 100)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 0)

        // A repair fills in an older row; the newest row is untouched.
        client.rows[0] = row(1, role: "assistant", text: "Repaired reply", timestamp: 102)
        now = now.addingTimeInterval(16)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 0)
        now = now.addingTimeInterval(300)
        #expect(try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) == 1)
    }

    /// Serves each page from the rows as they were when the request arrived,
    /// holding the first request open until released.
    private final class HeldClient: HermesRPCClientProtocol {
        var onEvent: ((String, [String: Any]) -> Void)?
        var rows: [[String: Any]] = []
        var requests = 0
        var holdBackground = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func connect() async throws {}
        func close() {}
        func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }

        func fetchHTTP(_ path: String) async throws -> [String: Any] {
            requests += 1
            let page = rows
            if requests == 1 || (holdBackground && !path.contains("opening")) {
                await withCheckedContinuation { held.append($0) }
            }
            return ["messages": page, "pagination": ["returned": page.count]]
        }

        func release() {
            holdBackground = false
            let reads = held
            held.removeAll()
            for read in reads { read.resume() }
        }
    }

    @Test func aNewerSessionSnapshotDoesNotJoinAnOlderRead() async throws {
        let client = HeldClient()
        client.rows = [row(1, role: "assistant", text: "First reply", timestamp: 102)]
        let replies = SessionUnreadReplies(client: client)
        let seenAt = Date(timeIntervalSince1970: 100)
        let older = Task { try await replies.count(session: session(updatedAt: 200), profileID: "bot", after: seenAt) }
        for _ in 0..<1_000 where client.requests == 0 { await Task.yield() }

        client.rows.append(row(2, role: "assistant", text: "Second reply", timestamp: 103))
        let newer = Task { try await replies.count(session: session(updatedAt: 201), profileID: "bot", after: seenAt) }
        for _ in 0..<1_000 where client.requests == 1 { await Task.yield() }
        // The newer caller issued its own request instead of joining the held one.
        #expect(client.requests == 2)
        client.release()
        #expect(try await older.value == 1)
        #expect(try await newer.value == 2)
    }

    @Test func badgeReadsAreBoundedAndOpeningDoesNotWaitForThem() async throws {
        let client = HeldClient()
        client.holdBackground = true
        client.rows = [row(1, role: "assistant", text: "Reply", timestamp: 102)]
        let replies = SessionUnreadReplies(client: client)
        let seenAt = Date(timeIntervalSince1970: 100)
        let badgeTasks = (0..<12).map { index in
            Task {
                try await replies.count(
                    session: session(updatedAt: 200 + Double(index)), profileID: "bot",
                    after: seenAt)
            }
        }
        for _ in 0..<1_000 where client.requests < 3 { await Task.yield() }
        #expect(client.requests == 3)
        let opening = HermesSession(
            id: "opening", title: "Opening", preview: "", startedAt: nil,
            messageCount: 1, source: "test")
        let projected = try await replies.project(
            session: opening, profileID: "bot", after: seenAt, through: Date(timeIntervalSince1970: 120))
        #expect(projected.count == 1)
        #expect(client.requests == 4)
        for task in badgeTasks { task.cancel() }
        // Let cancelled consumers relinquish their queued reads before freeing slots.
        await Task.yield()
        client.release()
        for task in badgeTasks {
            await #expect(throws: CancellationError.self) { _ = try await task.value }
        }
    }

    @Test func staleSessionTimestampDoesNotHideUnreadReplyFromBadge() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "Unread reply", timestamp: 102)]
        let session = HermesSession(
            id: "stored-session", profileID: "bot", title: "Chat", preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: 100), messageCount: 1, source: "test")
        let seenAt = Date(timeIntervalSince1970: 100)
        let status = SidebarSessionStatusResolver.resolve(
            session: session, summary: nil, activeSessionID: nil, activeStatus: nil, attention: nil,
            seenAt: seenAt, isProfileBaselined: true)
        #expect(status == .none)
        #expect(status.allowsUnreadCount)
        let badge = try await SessionUnreadReplies(client: client).projectBadge(
            session: session, profileID: "bot", after: seenAt)
        #expect(badge.projection.count == 1)
        #expect(badge.projection.firstRowID == 1)
        #expect(badge.refreshAfter == .seconds(15))
    }

    @Test func idleBadgeInventoryStaggersProbesAndKeepsTheHistoryBackstop() async throws {
        let client = Client()
        let seen = Date(timeIntervalSince1970: 100)
        client.rows = [row(1, role: "assistant", text: "Read", timestamp: 99)]
        let started = Date(timeIntervalSince1970: 1_000)
        var now = started
        let replies = SessionUnreadReplies(client: client, now: { now })
        let sessions = (0..<48).map {
            HermesSession(
                id: "session-\($0)", profileID: "bot", title: "Chat", preview: "", startedAt: nil,
                updatedAt: seen, messageCount: 1, source: "test")
        }
        var intervals: Set<Duration> = []
        for second in stride(from: 0, through: 300, by: 15) {
            now = started.addingTimeInterval(Double(second))
            for session in sessions {
                let badge = try await replies.projectBadge(session: session, profileID: "bot", after: seen)
                #expect(badge.projection.count == 0)
                if second == 0 { intervals.insert(badge.refreshAfter) }
            }
            if second == 15 { #expect(client.paths.count == sessions.count) }
        }
        #expect(intervals.count > 1)
        #expect(client.paths.count <= sessions.count * 6)
        #expect(client.paths.filter { !$0.contains("limit=1&") }.count == sessions.count * 2)
    }

    @Test func idleBadgeRechecksWhenMetadataChangesAndRepairsCanSurfaceWithoutIt() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "system", text: "Notice", timestamp: 101),
            row(2, role: "system", text: "Latest activity", timestamp: 102),
        ]
        let started = Date(timeIntervalSince1970: 1_000)
        var now = started
        let replies = SessionUnreadReplies(client: client, now: { now })
        let seen = Date(timeIntervalSince1970: 100)
        func badge(updatedAt: Double) async throws -> (
            projection: SessionUnreadReplies.Projection, refreshAfter: Duration
        ) {
            try await replies.projectBadge(session: session(updatedAt: updatedAt), profileID: "bot", after: seen)
        }
        #expect(try await badge(updatedAt: 99).refreshAfter >= .seconds(60))
        #expect(client.paths.count == 1)
        now = started.addingTimeInterval(1)
        #expect(try await badge(updatedAt: 100).projection.count == 0)
        #expect(client.paths.count == 2)
        client.rows[0]["role"] = "assistant"
        now = started.addingTimeInterval(300)
        #expect(try await badge(updatedAt: 100).projection.firstRowID == 1)
        #expect(client.paths.count == 3)
    }

    @Test func idleBadgeRechecksWhenOnlyTheMessageCountChanges() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "Read", timestamp: 99)]
        let seen = Date(timeIntervalSince1970: 100)
        let replies = SessionUnreadReplies(client: client)
        func chat(messages: Int) -> HermesSession {
            HermesSession(
                id: "session", profileID: "bot", title: "Chat", preview: "", startedAt: nil,
                updatedAt: seen, messageCount: messages, source: "test")
        }
        let before = try await replies.projectBadge(session: chat(messages: 1), profileID: "bot", after: seen)
        #expect(before.refreshAfter > .seconds(15))
        client.rows.append(row(2, role: "assistant", text: "Unread", timestamp: 101))
        let after = try await replies.projectBadge(session: chat(messages: 2), profileID: "bot", after: seen)
        #expect(after.projection.firstRowID == 2)
        #expect(client.paths.count == 2)
    }

    @Test func projectionReturnsFirstUnreadStoredRowAndHonorsCutoff() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "Read", timestamp: 100),
            row(2, role: "user", text: "Question", timestamp: 101),
            row(3, role: "assistant", text: "First", timestamp: 102),
            row(4, role: "assistant", text: "Later", timestamp: 104),
        ]
        let projection = try await SessionUnreadReplies(client: client).project(
            session: session(), profileID: "bot", after: Date(timeIntervalSince1970: 100),
            through: Date(timeIntervalSince1970: 103))
        #expect(projection.count == 1)
        #expect(projection.firstRowID == 3)
    }

    @Test func botCountsCountDistinctSessionsAndPreservePartialState() async throws {
        let client = Client()
        client.rows = [
            row(1, role: "assistant", text: "First", timestamp: 101),
            row(2, role: "assistant", text: "Second", timestamp: 102),
        ]
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let seen = SidebarSessionSeenStore(defaults: defaults)
        seen.baseline(profileID: "a", sessions: [])
        seen.baseline(profileID: "b", sessions: [])
        func session(_ id: String, _ profile: String) -> HermesSession {
            HermesSession(
                id: id, profileID: profile, title: "Chat", preview: "", startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: 102), messageCount: 2, source: "test")
        }
        let first = session("one", "a")
        let second = session("two", "a")
        let other = session("one", "b")
        let automation = HermesSession(
            id: "cron", profileID: "a", title: "Scheduled", preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: 102), messageCount: 2, source: "cron")
        for item in [first, second, other, automation] {
            seen.markSeen(profileID: item.profileID, sessionID: item.id, at: Date(timeIntervalSince1970: 100))
        }
        let service = SessionUnreadReplies(client: client)
        let result = try await service.botCounts(
            sessions: [first, first, second, other, automation], scopeProfileID: nil, seenStore: seen, incomplete: true)
        #expect(result.counts == ["a": 2, "b": 1])
        #expect(result.unreadSessions == [first.scopedID, second.scopedID, other.scopedID])
        #expect(result.incomplete)
        #expect(client.paths.count == 3)
        let count = try await service.count(
            session: automation, profileID: "a", after: Date(timeIntervalSince1970: 100))
        #expect(count == 2)
    }

    @Test func botCountsRebuildAfterTheAgeLimitEvenWithAnUnfinishedFailureScan() async throws {
        let client = Client()
        client.rows = (1...503).map { row($0, role: "tool", text: "Activity", timestamp: Double($0)) }
        client.rows[500] = row(501, role: "user", text: "Question", timestamp: 501)
        client.rows[501] = row(502, role: "assistant", text: "Unread reply", timestamp: 502)
        client.rows[502] = row(503, role: "system", text: "Notice", timestamp: 503)
        let chat = session(updatedAt: 503)
        let seen = SidebarSessionSeenStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        seen.baseline(profileID: "bot", sessions: [])
        seen.markSeen(profileID: "bot", sessionID: chat.id, at: Date(timeIntervalSince1970: 100))
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        func count() async throws -> Int {
            try await replies.botCounts(
                sessions: [chat], scopeProfileID: nil, seenStore: seen, incomplete: false
            ).counts["bot", default: 0]
        }
        #expect(try await count() == 1)
        client.rows[501]["display_kind"] = "hidden"
        now = now.addingTimeInterval(299)
        #expect(try await count() == 1)
        now = now.addingTimeInterval(1)
        #expect(try await count() == 0)
        #expect(client.paths.count == 2)
    }

    @Test func unavailableHistoryDoesNotInventACount() async {
        let client = Client()
        client.fails = true
        await #expect(throws: (any Error).self) {
            try await SessionUnreadReplies(client: client).count(
                session: session(), profileID: nil, after: .distantPast)
        }
    }

    @Test func largeBadgeInventoryRevalidatesOnlyTheChangedSession() async throws {
        let client = Client()
        client.rows = [row(1, role: "assistant", text: "Unread reply", timestamp: 101)]
        let seen = SidebarSessionSeenStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        seen.baseline(profileID: "bot", sessions: [])
        var now = Date(timeIntervalSince1970: 1_000)
        let replies = SessionUnreadReplies(client: client, now: { now })
        func conversation(_ id: Int, updated: Int = 102) -> HermesSession {
            HermesSession(
                id: "session-\(id)", profileID: "bot", title: "Chat", preview: "", startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: Double(updated)), messageCount: 1, source: "test")
        }
        var sessions = (0..<257).map { conversation($0) }
        let initial = try await replies.botCounts(
            sessions: sessions, scopeProfileID: nil, seenStore: seen, incomplete: false)
        #expect(initial.counts == ["bot": 257])
        #expect(client.paths.count == 257)

        client.paths.removeAll()
        now = now.addingTimeInterval(16)
        sessions[0] = conversation(0, updated: 103)
        let refreshed = try await replies.botCounts(
            sessions: sessions, scopeProfileID: nil, seenStore: seen, incomplete: false)
        #expect(refreshed == initial)
        #expect(client.paths.count == 1)
        #expect(client.paths.first?.contains("/session-0/messages?limit=1&") == true)
    }

    @Test func missingTimestampsCannotBecomeUnreadReplies() async {
        let client = Client()
        client.rows = [["id": 1, "role": "assistant", "content": "Unknown date"]]
        await #expect(throws: (any Error).self) {
            try await SessionUnreadReplies(client: client).count(
                session: session(), profileID: nil, after: .distantPast)
        }
    }
}
