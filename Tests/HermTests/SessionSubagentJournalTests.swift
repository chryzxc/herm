import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionSubagentJournalTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test func modelMarksRecognizeFamiliesAndLeaveUnknownModelsUnbranded() {
        #expect(SessionSubagentIdentity.mark(for: "GPT-4.1-mini") == .openAI)
        #expect(SessionSubagentIdentity.mark(for: "anthropic/claude-sonnet") == .claude)
        #expect(SessionSubagentIdentity.mark(for: "openrouter/vendor/model") == .openRouter)
        #expect(SessionSubagentIdentity.mark(for: "local-model") == nil)
    }

    @Test func longAssignmentDoesNotRepeatUnderItsGeneratedTitle() {
        var worker = HermesSubagent(
            id: "review", goal: String(repeating: "Review configuration examples. ", count: 5), status: "stale")
        let title = SessionSubagentJournalProjection.title(worker)
        #expect(SessionSubagentJournalProjection.preview(worker, title: title) == nil)
        worker.latestActivity = "Reading examples"
        #expect(SessionSubagentJournalProjection.preview(worker, title: title) == "Reading examples")
    }

    @Test func workerSpansShareAnAxisAndExcludeUncertainTimes() {
        let workers = [
            HermesSubagent(id: "live", goal: "", status: "running", startedAt: start + 3),
            HermesSubagent(id: "done", goal: "", status: "completed", startedAt: start, durationSeconds: 8),
            HermesSubagent(id: "old", goal: "", status: "stale", startedAt: start - 20),
            HermesSubagent(id: "bad", goal: "", status: "failed", startedAt: start, completedAt: start - 1),
        ]
        let timeline = SessionWorkerTimeline(workers: workers, connected: true, now: start + 10)
        #expect(timeline.domain == DateInterval(start: start, duration: 10))
        #expect(timeline.intervals["live"]?.duration == 7)
        #expect(timeline.intervals["done"]?.duration == 8)
        #expect(timeline.intervals.count == 2)
        let offline = SessionWorkerTimeline(workers: workers, connected: false, now: start + 10)
        #expect(offline.intervals["live"] == nil)
        #expect(offline.domain?.duration == 8)
        #expect(SessionSubagentJournalProjection.Group(workers[0], connected: false) == .notCurrent)
    }

    @Test func searchIncludesToolDetailsAndResults() {
        let row = SessionTraceRow(
            id: "step", kind: .tool, title: "Read file", timing: .unavailable,
            result: "Three matches", toolName: "read_file", context: "/workspace/report.md")
        for term in ["READ_FILE", "report.md", "three", "Read file"] {
            #expect(SessionSubagentJournalProjection.matches(row, search: term))
        }
        #expect(!SessionSubagentJournalProjection.matches(row, search: "unrelated"))
    }

    @Test func actionLabelsKeepFileNamesWithoutLongDirectoryPrefixes() {
        #expect(
            SessionSubagentJournalProjection.actionLabel("Run python3 /workspace/scripts/check.py")
                == "Run python3 check.py")
        #expect(
            SessionSubagentJournalProjection.actionLabel("Read /tmp/project/report.md")
                == "Read report.md")
        #expect(SessionSubagentJournalProjection.actionLabel("Read report.md") == "Read report.md")
    }

    @Test func journalScopesHistoryToTheSelectedWorkerAndDoesNotInventCurrentWork() {
        let worker = HermesSubagent(id: "worker", goal: "Run tests", status: "running")
        let owner = SessionTraceRow(id: "agent:worker", kind: .agent, title: "Run tests", timing: .unavailable)
        let nested = SessionTraceRow(
            id: "agent:nested", parentID: owner.id, kind: .agent, title: "Nested work", timing: .unavailable)
        let earlier = SessionTraceRow(
            id: "earlier", parentID: owner.id, kind: .tool, title: "Earlier call", start: start, timing: .runtime)
        let now = SessionTraceRow(
            id: "active", parentID: owner.id, kind: .tool, title: "Current call", start: start + 2, timing: .runtime,
            active: true)
        let inferred = SessionTraceRow(
            id: "inferred", parentID: owner.id, kind: .model, title: "Model call", start: start, timing: .observed)
        let unrelated = SessionTraceRow(
            id: "unrelated", parentID: nested.id, kind: .tool, title: "Nested worker's call", timing: .unavailable)
        let turns = [
            SessionTraceTurn(id: "one", title: "First", start: start, rows: [owner, earlier, nested, unrelated]),
            SessionTraceTurn(id: "two", title: "Next", start: start + 2, rows: [owner, earlier, now, inferred]),
        ]
        let history = SessionSubagentJournalProjection.History(workerID: worker.id, turns: turns)
        #expect(history.events.map(\.id) == [now.id, earlier.id, nested.id])
        #expect(history.earlierEvents.map(\.id) == [earlier.id, nested.id])
        #expect(history.current(connected: true, worker: worker)?.id == now.id)
        #expect(history.current(connected: false, worker: worker) == nil)
        var stale = worker
        stale.status = "stale"
        #expect(history.current(connected: true, worker: stale) == nil)
    }

    @Test func capturedHistoryDoesNotNeedAParentTimelineRow() {
        let progress = AgentActivity(
            id: UUID(), timestamp: start, agentID: "worker", kind: "subagent.progress",
            text: "Comparing the fixtures", toolName: nil, handoffTarget: nil, traceTiming: .runtime)
        let startTool = AgentActivity(
            id: UUID(), timestamp: start + 1, agentID: "worker", kind: "subagent.tool",
            text: "/workspace/report.md", toolName: "read_file", handoffTarget: nil, traceCallID: "call",
            traceTiming: .runtime)
        let finishedTool = AgentActivity(
            id: UUID(), timestamp: start + 2, agentID: "worker", kind: "subagent.tool.complete",
            text: "Report contents", toolName: "read_file", handoffTarget: nil, traceCallID: "call",
            traceTiming: .runtime)
        let otherWorker = AgentActivity(
            id: UUID(), timestamp: start, agentID: "other", kind: "subagent.thinking",
            text: "Other work", toolName: nil, handoffTarget: nil)
        let history = SessionSubagentJournalProjection.History(
            workerID: "worker", turns: [], captured: [otherWorker, progress, startTool, finishedTool])
        #expect(history.workerRow == nil)
        #expect(history.linkedRows.isEmpty)
        #expect(history.events.map(\.result) == ["Report contents", "Comparing the fixtures"])
        #expect(history.events.first?.context == "/workspace/report.md")
        #expect(history.events.allSatisfy { !$0.active })
    }

    @Test func readsOnlyTheScopedChildAndProjectsRealStoredToolHistory() async throws {
        let rpc = JournalArchiveRPC()
        let key = SessionSubagentArchive.Key(
            owner: "parent", workerID: "worker", sessionID: "child", profileID: "test-profile")
        let page = try await SessionSubagentArchive.load(key, client: rpc)
        #expect(
            rpc.paths == [
                "/api/sessions/child/messages?limit=160&order=latest&profile=test-profile&offset=0&include_compacted=true&inline_images=false"
            ])
        #expect(page.rows.count == 2)
        #expect(page.rows.first?.id == "tool:agent:6:worker:c1")
        #expect(page.rows.first?.result == "Checks passed")
        #expect(page.rows.last?.result == "Done")
        #expect(page.rows.allSatisfy { !$0.active })
        rpc.responseSession = "another-child"
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await SessionSubagentArchive.load(key, client: rpc)
        }
    }

    @Test func traceJumpAcceptsOnlyTheRequestedWorkersOwnEvent() {
        let worker = SessionTraceRow(id: "agent:worker", kind: .agent, title: "Run tests", timing: .unavailable)
        let failure = SessionTraceRow(
            id: "failed", parentID: worker.id, kind: .tool, title: "Run tests", timing: .unavailable,
            outcome: "Failed")
        let other = SessionTraceRow(
            id: "other", parentID: "agent:other", kind: .tool, title: "Run tests", timing: .unavailable)
        let rows = [worker, failure, other]
        #expect(SessionTraceFocus(workerID: "worker", rowID: "failed").target(in: rows) == "failed")
        #expect(SessionTraceFocus(workerID: "worker", rowID: "other").target(in: rows) == worker.id)
        #expect(SessionTraceFocus(workerID: "missing", rowID: "failed").target(in: rows) == nil)
    }

    @Test func aRunningMainSessionDoesNotMakeAStaleWorkerOrItsToolLive() throws {
        let worker = HermesSubagent(id: "stale", goal: "Run tests", status: "stale", startedAt: start)
        let call = ActiveToolCall(
            id: "tool", name: "terminal", input: "swift test", context: "", startedAt: start + 1,
            isComplete: false, agentID: worker.id, traceTiming: .runtime)
        let turns = SessionTraceProjection.make(
            turns: [.init(id: "request", title: "Build project", start: start)], live: [call], agents: [worker],
            working: true, connected: true)
        let rows = try #require(turns.first).rows
        let agent = try #require(rows.first { $0.kind == .agent })
        let tool = try #require(rows.first { $0.kind == .tool })
        #expect(agent.outcome == "Not current")
        #expect(!agent.active)
        #expect(!tool.active)
    }
}

@MainActor
private final class JournalArchiveRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var paths: [String] = []
    var responseSession = "child"
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        paths.append(path)
        let call = #"[{"id":"c1","type":"function","function":{"name":"terminal","arguments":"{}"}}]"#
        return [
            "session_id": responseSession, "profile": "test-profile",
            "messages": [
                ["id": 1, "role": "user", "content": "Run fixtures", "timestamp": 100.0],
                ["id": 2, "role": "assistant", "content": "", "tool_calls": call, "timestamp": 110.0],
                [
                    "id": 3, "role": "tool", "content": "Checks passed", "tool_call_id": "c1",
                    "tool_name": "terminal", "timestamp": 120.0,
                ],
                ["id": 4, "role": "assistant", "content": "Done", "timestamp": 130.0],
            ],
        ]
    }
}
