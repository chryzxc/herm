import Foundation
import Testing

@testable import Herm

struct SessionTraceTests {
    @Test func dispatchMergePreservesTranscriptOrderAndStableTies() {
        func turn(_ id: String, _ time: TimeInterval) -> SessionTraceTurn {
            SessionTraceTurn(id: id, title: id, start: Date(timeIntervalSince1970: time))
        }
        let transcript = [turn("a", 10), turn("b", 30), turn("c", 20)]
        let bots = [turn("bot-z", 30), turn("bot-mid", 15), turn("bot-a", 30)]
        #expect(
            SessionTraceProjection.interleave(transcript, with: bots).map(\.id)
                == ["a", "bot-mid", "b", "c", "bot-a", "bot-z"])
    }

    @Test func participantRequestDeduplicationKeepsOrderAndSeparatesBots() {
        let first = ChatMessage(role: .user, text: "first", botProfileID: "a")
        let second = ChatMessage(role: .user, text: "second", botProfileID: "b")
        let replies = [
            ChatMessage(role: .hermes, text: "reply", botProfileID: "a"),
            ChatMessage(role: .hermes, text: "another", botProfileID: "a"),
        ]
        let participants = SessionBotParticipants.collect(messages: [first] + replies + [second] + replies)
        #expect(participants.map(\.id) == ["a", "b"])
        #expect(participants[0].requestIDs == [first.id.uuidString, second.id.uuidString])
        #expect(participants[1].requestIDs == [second.id.uuidString])
    }

    @Test func rulerLabelsAreCompact() {
        #expect(SessionTraceCanvas.tickLabel(0) == "0s")
        #expect(SessionTraceCanvas.tickLabel(43) == "43s")
        #expect(SessionTraceCanvas.tickLabel(59.6) == "1m")
        #expect(SessionTraceCanvas.tickLabel(163) == "2m 43s")
        #expect(SessionTraceCanvas.tickLabel(2670) == "44m 30s")
        #expect(SessionTraceCanvas.tickLabel(3600) == "1h")
        #expect(SessionTraceCanvas.tickLabel(15540) == "4h 19m")
    }

    private let origin = Date(timeIntervalSince1970: 1_000)
    private func call(_ id: String, _ offset: Double, duration: Double? = nil, agent: String? = nil)
        -> ActiveToolCall
    {
        ActiveToolCall(
            id: id, name: "terminal", input: "swift test", context: "swift test",
            startedAt: origin.addingTimeInterval(offset), isComplete: duration != nil,
            completedAt: duration.map { origin.addingTimeInterval(offset + $0) }, agentID: agent,
            traceDuration: duration, traceTiming: .observed)
    }
    private func project(
        _ calls: [ActiveToolCall], agents: [HermesSubagent] = [], connected: Bool = true
    ) -> [SessionTraceRow] {
        SessionTraceProjection.make(
            turns: [.init(id: "turn", title: "Request", start: origin, calls: calls)],
            live: [], agents: agents, working: true, connected: connected)[0].rows
    }

    @Test func cachedHistoryAcceptsLateToolCompletion() {
        let turns = [
            SessionTraceTurn(id: "first", title: "First", start: origin, calls: [call("old", 1)]),
            SessionTraceTurn(id: "last", title: "Last", start: origin.addingTimeInterval(10)),
        ]
        let cache = SessionTraceProjection.HistoryCache()
        func project(_ live: [ActiveToolCall], cache: SessionTraceProjection.HistoryCache?) -> [SessionTraceTurn] {
            SessionTraceProjection.make(
                turns: turns, live: live, agents: [], working: true, connected: true, cache: cache, historyRevision: 1)
        }
        _ = project([], cache: cache)
        let current = [call("new", 12)]
        #expect(project(current, cache: cache) == project(current, cache: nil))
        #expect(cache.reused == 1)
        #expect(cache.indexBuildCount == 1)
        #expect(cache.visitedTurnCount == 1)
        let late = current + [call("old", 1, duration: 2)]
        #expect(project(late, cache: cache) == project(late, cache: nil))
        #expect(cache.reused == 1)
        #expect(cache.visitedTurnCount == 2)
    }

    @Test func newTimelineTurnsReuseCompletedRowsAndKeepDuplicateCallOwnership() {
        var input = (0..<480).map { index in
            SessionTraceTurn(
                id: "turn-\(index)", title: "Request \(index)", start: origin.addingTimeInterval(Double(index) * 10),
                calls: [call("tool-\(index)", Double(index) * 10 + 1, duration: 1)])
        }
        let cache = SessionTraceProjection.HistoryCache()
        func project(_ live: [ActiveToolCall] = [], cache: SessionTraceProjection.HistoryCache?, revision: UInt64)
            -> [SessionTraceTurn]
        {
            SessionTraceProjection.make(
                turns: input, live: live, agents: [], working: true, connected: true, cache: cache,
                historyRevision: revision)
        }

        input[input.count - 1].calls.append(call("tool-4", 4_791))
        _ = project(cache: cache, revision: 1)
        input[input.count - 1].calls.removeLast()
        input.append(.init(id: "new", title: "New request", start: origin.addingTimeInterval(4_800)))
        let late = [call("tool-4", 41, duration: 2)]
        #expect(project(late, cache: cache, revision: 2) == project(late, cache: nil, revision: 2))
        #expect(cache.visitedTurnCount == 3)

        input.insert(.init(id: "older", title: "Older request", start: origin.addingTimeInterval(-10)), at: 0)
        #expect(project(cache: cache, revision: 3) == project(cache: nil, revision: 3))
        #expect(cache.visitedTurnCount == input.count)
    }

    @Test func newDelegateActivityKeepsUnrelatedHistoryCached() {
        let turns = [
            SessionTraceTurn(id: "first", title: "First", start: origin),
            SessionTraceTurn(id: "last", title: "Last", start: origin.addingTimeInterval(10)),
        ]
        let worker = HermesSubagent(
            id: "delegate", goal: "Read", status: "running", startedAt: origin.addingTimeInterval(11))
        let progress = AgentActivity(
            id: UUID(), timestamp: origin.addingTimeInterval(12), agentID: worker.id,
            kind: "subagent.tool", text: "Reading", toolName: "read_file", handoffTarget: nil,
            traceTiming: .observed)
        let cache = SessionTraceProjection.HistoryCache()
        _ = SessionTraceProjection.make(
            turns: turns, live: [], agents: [], working: true, connected: true, cache: cache)
        let projected = SessionTraceProjection.make(
            turns: turns, live: [], agents: [worker], working: true, connected: true,
            activities: [progress], cache: cache)
        #expect(cache.reused == 1)
        #expect(projected[1].rows.contains { $0.id == "event:" + progress.id.uuidString })
    }

    @Test func parallelToolsKeepOffsetsAndMeasuredDuration() throws {
        let rows = project([call("a", 2, duration: 8), call("b", 4, duration: 3)])
        let a = try #require(rows.first { $0.id == "tool:session:a" })
        let b = try #require(rows.first { $0.id == "tool:session:b" })
        #expect(a.start == origin.addingTimeInterval(2))
        #expect(b.start == origin.addingTimeInterval(4))
        #expect(a.elapsed(at: .distantFuture) == 8)
        #expect(a.end! > b.start!)
    }

    @Test func liveCompletionReplacesHistoryAndDoesNotInventSuccess() {
        let old = call("same", 2)
        let live = call("same", 2, duration: 5)
        let result = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin, calls: [old, old])],
            live: [live], agents: [], working: false, connected: true)
        #expect(result[0].toolCount == 1)
        #expect(result[0].rows.last?.duration == 5)
        #expect(result[0].rows.last?.status == "Finished · outcome unavailable")
    }

    @Test func missingAndReplayedTimingStayUnplaced() {
        var restored = call("restored", 3, duration: 2)
        restored.traceTiming = nil
        var replayed = call("replayed", 4)
        replayed.traceTiming = .unavailable
        let rows = project([restored, replayed])
        #expect(rows.filter { $0.kind == .tool }.allSatisfy { $0.start == nil && !$0.active })
        #expect(rows.first { $0.id == "tool:session:restored" }?.duration == 2)
        let disconnected = project([call("running", 2)], connected: false)
        #expect(disconnected.allSatisfy { !$0.active })
    }

    @Test func hierarchySearchPreservesAncestorsAndCyclesCannotHideTools() {
        let a = HermesSubagent(
            id: "a", name: "Writer", parentID: "b", goal: "Copy", status: "running",
            startedAt: origin)
        let b = HermesSubagent(
            id: "b", name: "Coder", parentID: "a", goal: "Code", status: "running",
            startedAt: origin)
        let rows = project([call("compile", 2, agent: "a")], agents: [a, b, a])
        let visible = SessionTraceProjection.visible(
            rows, collapsed: ["agent:a"], query: "swift test")
        #expect(Set(visible.map(\.row.id)) == ["turn:turn", "agent:a", "tool:agent:1:a:compile"])
        #expect(SessionTraceProjection.visible(rows, collapsed: [], query: "").count == rows.count)
    }

    @Test func durationsAndOutcomesUseStructuredEvidence() {
        #expect(SessionTraceProjection.measuredDuration(-1) == nil)
        #expect(SessionTraceProjection.measuredDuration(Double.infinity) == nil)
        #expect(SessionTraceProjection.measuredDuration(true) == nil)
        #expect(SessionTraceProjection.measuredDuration(0) == 0)
        #expect(SessionTraceProjection.outcome(["exit_code": 1]) == "Failed")
        #expect(SessionTraceProjection.outcome(["success": true]) == "Succeeded")
        #expect(SessionTraceProjection.outcome("failed to find an optional file") == nil)
    }

    @Test func separateTurnsDoNotInheritEveryDelegate() {
        let first = SessionTraceTurn(id: "one", title: "One", start: origin)
        let second = SessionTraceTurn(id: "two", title: "Two", start: origin.addingTimeInterval(20))
        let worker = HermesSubagent(
            id: "a", goal: "First", status: "running", startedAt: origin.addingTimeInterval(1))
        let turns = SessionTraceProjection.make(
            turns: [first, second], live: [call("new", 22)],
            agents: [worker], working: true, connected: true)
        #expect(turns[0].agentCount == 1)
        #expect(turns[1].agentCount == 0)
        #expect(turns[0].rows.first { $0.kind == .agent }?.active == true)
        #expect(turns[1].toolCount == 1)
    }

    @Test @MainActor func gatewayRetainsDurationAndRejectsOtherSessionMetadata() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: url, initialSessionID: "one", botActivityFileURL: url)
        model.receiveGatewayEvent(
            "tool.start",
            params: ["session_id": "one", "payload": ["tool_id": "call", "name": "terminal"]])
        model.receiveGatewayEvent(
            "tool.complete",
            params: ["session_id": "other", "payload": ["tool_id": "call", "duration_s": 99]])
        #expect(model.activeToolCalls.first?.isComplete == false)
        model.receiveGatewayEvent(
            "tool.complete",
            params: [
                "session_id": "one",
                "payload": ["tool_id": "call", "duration_s": 2.5, "result": ["exit_code": 1]],
            ])
        #expect(model.activeToolCalls.first?.traceDuration == 2.5)
        #expect(model.activeToolCalls.first?.traceOutcome == "Failed")
        #expect(model.activeToolCalls.first?.traceTiming == .observed)
        model.receiveGatewayEvent(
            "tool.start",
            params: [
                "session_id": "one", "herm_trace_replayed": true,
                "payload": ["tool_id": "replayed", "name": "read"],
            ])
        #expect(model.activeToolCalls.last?.traceTiming == .unavailable)
    }

    @Test func pairedChildEventsProduceSpansWhileProgressRemainsAMarker() {
        let start = AgentActivity(
            id: UUID(), timestamp: origin, agentID: "a", kind: "subagent.tool", text: "Compile",
            toolName: "terminal", handoffTarget: nil, traceCallID: "c", traceTiming: .observed)
        let end = AgentActivity(
            id: UUID(), timestamp: origin.addingTimeInterval(4), agentID: "a",
            kind: "subagent.tool.complete", text: "Done",
            toolName: "terminal", handoffTarget: nil, traceCallID: "c", traceTiming: .observed,
            traceDuration: 3.5)
        #expect(start.traceCallID == "c")
        #expect(end.traceDuration == 3.5)
        let progress = AgentActivity(
            id: UUID(), timestamp: origin.addingTimeInterval(5), agentID: "a",
            kind: "subagent.tool",
            text: "Read file",
            toolName: "read_file", handoffTarget: nil, traceTiming: .observed)
        let worker = HermesSubagent(id: "a", goal: "Compile", status: "running", startedAt: origin)
        let turns = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin)], live: [], agents: [worker],
            working: false, connected: true, activities: [start, end, progress])
        #expect(turns[0].toolCount == 1)
        #expect(turns[0].rows.first { $0.kind == .tool }?.duration == 3.5)
        #expect(turns[0].rows.filter { $0.kind == .marker }.count == 1)
        #expect(SessionTraceProjection.agentCalls([end]).first?.traceTiming == .unavailable)
    }

    @Test func delegatesWithoutStartTimesAreListedByTheirTask() throws {
        let started = AgentActivity(
            id: UUID(), timestamp: origin.addingTimeInterval(3), agentID: "a",
            kind: "subagent.start", text: "Started", toolName: nil, handoffTarget: nil,
            traceTiming: .observed)
        let skill = AgentActivity(
            id: UUID(), timestamp: origin.addingTimeInterval(4), agentID: "a",
            kind: "subagent.tool", text: "testing", toolName: "skill_view", handoffTarget: nil,
            traceTiming: .observed)
        let done = HermesSubagent(
            id: "a", goal: "Write the parser tests\nthen report", status: "complete",
            completedAt: origin.addingTimeInterval(9))
        let running = HermesSubagent(
            id: "b", goal: "Audit", status: "running", latestActivity: "Reading Package.swift")
        let rows = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin)], live: [], agents: [done, running],
            working: true, connected: true,
            activities: [
                started, skill,
                AgentActivity(
                    id: UUID(), timestamp: origin.addingTimeInterval(5), agentID: "b",
                    kind: "subagent.start", text: "", toolName: nil, handoffTarget: nil,
                    traceTiming: .observed),
            ])[0].rows
        let agent = try #require(rows.first { $0.id == "agent:a" })
        #expect(agent.title == "Write the parser tests")
        #expect(agent.activity == nil)
        #expect(rows.first { $0.id == "agent:b" }?.activity == "Reading Package.swift")
        #expect(rows.contains { $0.kind == .marker && $0.parentID == "agent:a" && $0.toolName == "skill_view" })
    }

    @Test func asynchronousChildKeepsGrowingAfterParentTurnEnds() throws {
        let worker = HermesSubagent(id: "a", goal: "Continue", status: "running", startedAt: origin)
        let row = try #require(
            SessionTraceProjection.make(
                turns: [.init(id: "t", title: "", start: origin)],
                live: [call("child", 2, agent: "a")], agents: [worker], working: false,
                connected: true)[0].rows.first { $0.kind == .tool })
        #expect(row.active)
        #expect(row.elapsed(at: origin.addingTimeInterval(12)) == 10)
        #expect(row.elapsed(at: origin.addingTimeInterval(13)) == 11)
    }

    @Test func idleUnfinishedToolsUseTheRecordedStopInsteadOfTheRefreshTime() throws {
        let stoppedAt = origin.addingTimeInterval(10)
        let turn = SessionTraceProjection.make(
            turns: [
                .init(
                    id: "t", title: "Stopped", start: origin, calls: [call("unfinished", 2)],
                    executionStart: origin, executionEnd: stoppedAt)
            ],
            live: [], agents: [], working: false, connected: true)[0]
        let tool = try #require(turn.rows.first { $0.kind == .tool })
        #expect(!tool.active)
        #expect(tool.end == stoppedAt)
        #expect(tool.elapsed(at: .distantFuture) == 8)
        let bounds = SessionTraceTimeBounds(turn)
        #expect(bounds.span(at: stoppedAt) == 10)
        #expect(bounds.span(at: stoppedAt.addingTimeInterval(3_600)) == 10)
    }

    @Test func idleUnfinishedToolsWithoutAStopKeepTheirDurationUnavailable() throws {
        let turn = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "Idle", start: origin, calls: [call("unfinished", 2)])],
            live: [], agents: [], working: false, connected: true)[0]
        let tool = try #require(turn.rows.first { $0.kind == .tool })
        #expect(!tool.active)
        #expect(tool.elapsed(at: .distantFuture) == nil)
        #expect(tool.status == "Not current")
    }

    @Test func pendingDelegatesDoNotKeepIdleSessionsRunning() throws {
        for status in ["queued", "pending"] {
            let worker = HermesSubagent(id: "a", goal: "Wait", status: status, startedAt: origin)
            let turn = SessionTraceProjection.make(
                turns: [.init(id: "t", title: "Idle", start: origin)],
                live: [call("child", 2, agent: "a")], agents: [worker], working: false,
                connected: true)[0]
            #expect(turn.rows.allSatisfy { !$0.active })
            let agent = try #require(turn.rows.first { $0.kind == .agent })
            #expect(agent.status == status.capitalized)
            let bounds = SessionTraceTimeBounds(turn)
            #expect(bounds.span(at: origin.addingTimeInterval(10)) == bounds.span(at: .distantFuture))
        }
    }

    @Test func jsonNumbersAreNotConfusedWithBooleans() throws {
        let payload = try #require(
            JSONSerialization.jsonObject(
                with: Data("{\"duration\":1,\"exit_code\":1,\"success\":false}".utf8))
                as? [String: Any])
        #expect(SessionTraceProjection.measuredDuration(payload["duration"]) == 1)
        #expect(SessionTraceProjection.outcome(["exit_code": payload["exit_code"]!]) == "Failed")
        #expect(SessionTraceProjection.outcome(["success": 1]) == nil)
        #expect(SessionTraceProjection.outcome(["exit_code": true]) == nil)
    }

    @Test func toolIDsStayDistinctAcrossOwnersAndSearchFindsTheirSteps() {
        let a = HermesSubagent(
            id: "a", name: "Writer", goal: "Copy", status: "complete", startedAt: origin)
        let b = HermesSubagent(
            id: "b", name: "Coder", goal: "Code", status: "complete", startedAt: origin)
        let rows = project(
            [
                call("shared", 1, duration: 2, agent: "a"),
                call("shared", 2, duration: 2, agent: "b"),
                call("agent:1:a:shared", 4, duration: 1),
            ], agents: [a, b])
        #expect(rows.filter { $0.kind == .tool }.count == 3)
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(
            SessionTraceProjection.visible(rows, collapsed: [], query: "Writer").contains {
                $0.row.id == "tool:agent:1:a:shared"
            })
    }

    @Test func replayedDelegateStartsDoNotGetArrivalTimeBars() {
        let worker = HermesSubagent(
            id: "a", goal: "Old turn", status: "complete", startedAt: origin, durationSeconds: 4)
        let event = AgentActivity(
            id: UUID(), timestamp: origin, agentID: "a", kind: "subagent.start", text: "",
            toolName: nil, handoffTarget: nil, traceTiming: .unavailable)
        let rows = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin)], live: [], agents: [worker],
            working: false, connected: true, activities: [event])[0].rows
        #expect(rows.first { $0.kind == .agent }?.start == nil)
        #expect(rows.first { $0.kind == .agent }?.duration == 4)
    }

    @Test func untimedDelegateStartsComeFromHermesCompletionAndDuration() {
        let worker = HermesSubagent(
            id: "a", goal: "Audit", status: "complete", completedAt: origin.addingTimeInterval(10),
            durationSeconds: 4)
        let legacy = AgentActivity(
            id: UUID(), timestamp: origin, agentID: "a", kind: "subagent.start", text: "",
            toolName: nil, handoffTarget: nil)
        let row = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin)], live: [], agents: [worker],
            working: false, connected: true, activities: [legacy])[0].rows.first { $0.kind == .agent }
        #expect(row?.start == origin.addingTimeInterval(6))
        #expect(row?.timing == .runtime)
    }

    @Test func longTurnMergesEveryLiveCompletionWithoutDuplicateRows() {
        let history = (0..<1_000).map { call("call-\($0)", Double($0)) }
        let completed = (0..<1_000).map { call("call-\($0)", Double($0), duration: 1) }
        let turn = SessionTraceProjection.make(
            turns: [.init(id: "t", title: "", start: origin, calls: history + history)],
            live: completed, agents: [], working: false, connected: true)[0]
        #expect(turn.toolCount == 1_000)
        #expect(turn.rows.filter { $0.kind == .tool }.allSatisfy { $0.duration == 1 && !$0.active })
    }

    @Test func legacyToolArchiveDecodesWithoutTraceMetadata() throws {
        let old = """
            {"id":"old","name":"read","input":"","context":"","startedAt":0,"isComplete":true}
            """
        let decoded = try JSONDecoder().decode(ActiveToolCall.self, from: Data(old.utf8))
        #expect(decoded.traceTiming == nil)
        #expect(decoded.traceDuration == nil)
    }

    @Test @MainActor func tabMigrationPreservesSelectedClosedAndRecentState() throws {
        let value = InspectorPresentation(
            selected: "Activity", closed: "Activity|Browser",
            recentClosed: ["Terminal", "Activity"])
        let data = try JSONEncoder().encode(value)
        let migrated = try JSONDecoder().decode(InspectorPresentation.self, from: data)
            .migratingActivity
        #expect(migrated.selected == "Timeline")
        #expect(migrated.closed == "Timeline|Browser")
        #expect(migrated.recentClosed == ["Terminal", "Timeline"])
        #expect(migrated.migratingActivity.selected == "Timeline")
        #expect(InspectorPresentation.migratedTab("Trace") == "Timeline")
    }

    @Test @MainActor func replyTextDoesNotReprojectAndSwitchingClearsExecution() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: url, initialSessionID: "one", botActivityFileURL: url)
        let requestID = UUID()
        let replyID = UUID()
        let request = ChatMessage(id: requestID, role: .user, text: "Check", timestamp: origin)
        model.messages = [
            request,
            ChatMessage(id: replyID, role: .hermes, text: "Starting", activity: [call("a", 1)]),
        ]
        let trace = SessionTraceModel()
        trace.update(model)
        let count = trace.projectionCount
        model.messages = [
            request,
            ChatMessage(id: replyID, role: .hermes, text: "More tokens", activity: [call("a", 1)]),
        ]
        trace.update(model)
        #expect(trace.projectionCount == count)
        #expect(trace.turns.first?.toolCount == 1)
        model.sessionID = "two"
        model.sessionStorageID = "two"
        model.messages = []
        model.activeToolCalls = []
        trace.update(model)
        #expect(trace.turns.isEmpty)
    }

    @Test func restoredHistoryUsesRequestAndResultTimestamps() {
        let rows: [[String: Any]] = [
            ["role": "user", "content": "Fix it", "timestamp": 1_000],
            [
                "role": "assistant", "content": "", "timestamp": 1_004,
                "tool_calls": [["id": "t1", "function": ["name": "terminal", "arguments": "{}"]]],
            ],
            ["role": "tool", "tool_call_id": "t1", "content": "ok", "timestamp": 1_007],
            ["role": "assistant", "content": "Done", "timestamp": 1_009],
        ]
        let call = DockModel.parseMessages(rows).messages.last?.activity.first
        #expect(call?.traceTiming == .runtime)
        #expect(call?.startedAt == Date(timeIntervalSince1970: 1_004))
        #expect(call?.completedAt == Date(timeIntervalSince1970: 1_007))

        let unstamped = DockModel.parseMessages([
            ["role": "user", "content": "Fix it"],
            [
                "role": "assistant", "content": "",
                "tool_calls": [["id": "t1", "function": ["name": "terminal", "arguments": "{}"]]],
            ],
            ["role": "tool", "tool_call_id": "t1", "content": "ok"],
            ["role": "assistant", "content": "Done"],
        ]).messages.last?.activity.first
        #expect(unstamped?.traceTiming == .unavailable)
    }

    /// session.resume drops the requesting row, so only the result's stamp survives.
    @Test func resumedToolRowsArePlacedAtTheirFinishStamp() {
        let activity =
            DockModel.parseMessages([
                ["role": "user", "content": "Fix it", "timestamp": 1_000],
                ["role": "tool", "name": "terminal", "context": "ls", "timestamp": 1_007],
                ["role": "assistant", "content": "Done", "reasoning": "Look first", "timestamp": 1_009],
            ]).messages.last?.activity ?? []
        let tool = activity.first { $0.name == "terminal" }
        #expect(tool?.traceTiming == .runtime)
        #expect(tool?.startedAt == Date(timeIntervalSince1970: 1_007))
        #expect(tool?.completedAt == Date(timeIntervalSince1970: 1_007))
        #expect(activity.first { $0.name == ActiveToolCall.thinkingName }?.traceTiming == .runtime)
        #expect(
            DockModel.parseMessages([
                ["role": "user", "content": "Fix it"], ["role": "tool", "name": "terminal"],
                ["role": "assistant", "content": "Done"],
            ]).messages.last?.activity.first?.traceTiming == .unavailable)
    }

    @Test func modelSpansFillRuntimeGapsBetweenToolBatches() {
        func runtime(_ id: String, _ offset: Double, _ duration: Double) -> ActiveToolCall {
            var value = call(id, offset, duration: duration)
            value.traceTiming = .runtime
            value.traceDuration = nil
            return value
        }
        let turn = SessionTraceProjection.make(
            turns: [
                .init(
                    id: "turn", title: "Request", start: origin,
                    calls: [runtime("a", 3, 2), runtime("b", 3, 4), runtime("c", 10, 1)])
            ],
            live: [], agents: [], working: false, connected: true)[0]
        let spans = turn.rows.filter { $0.kind == .model }
        #expect(spans.map(\.start) == [origin, origin.addingTimeInterval(7)])
        #expect(spans.map(\.end) == [origin.addingTimeInterval(3), origin.addingTimeInterval(10)])
        #expect(turn.modelCallCount == 2)
        #expect(turn.slowestRowID == "tool:session:b")
        // Observed (receive-time) steps never imply model spans.
        #expect(project([call("x", 3, duration: 1)]).allSatisfy { $0.kind != .model })
    }

    @Test func slowestStepNeedsTwoKnownDurations() {
        var turn = SessionTraceTurn(id: "turn", title: "Request", start: origin)
        turn.rows = [
            .init(id: "unknown", kind: .tool, title: "Tool", start: origin, timing: .observed),
            .init(id: "measured", kind: .tool, title: "Tool", start: origin, duration: 4, timing: .runtime),
        ]
        #expect(turn.slowestRowID == nil)
        turn.rows[0].duration = 2
        #expect(turn.slowestRowID == "measured")
    }

    @Test func replayAdvancesPausesAndRestartsAtTheEnd() {
        let start = Date(timeIntervalSince1970: 0)
        var replay = SessionTraceReplay(resumedAt: start, speed: 2)
        #expect(replay.time(at: start.addingTimeInterval(3), span: 20) == 6)
        replay.pause(at: start.addingTimeInterval(3), span: 20)
        #expect(replay.time(at: start.addingTimeInterval(30), span: 20) == 6)
        replay.play(at: start.addingTimeInterval(30), span: 20)
        #expect(replay.time(at: start.addingTimeInterval(100), span: 20) == 20)
        #expect(!replay.playing(at: start.addingTimeInterval(100), span: 20))
        replay.play(at: start.addingTimeInterval(100), span: 20)
        #expect(replay.time(at: start.addingTimeInterval(100), span: 20) == 0)
        #expect(SessionTraceReplay.visibleElapsed(offset: 5, elapsed: 4, at: 3) == nil)
        #expect(SessionTraceReplay.visibleElapsed(offset: 5, elapsed: 4, at: 7) == 2)
        #expect(SessionTraceReplay.visibleElapsed(offset: 5, elapsed: 4, at: 12) == 4)
    }

    @Test func allActivityStacksRequestsAndCollapsesIdleTime() throws {
        let later = origin.addingTimeInterval(3_600)
        var second = call("b", 0, duration: 4)
        second = ActiveToolCall(
            id: "b", name: "terminal", input: "", context: "", startedAt: later,
            isComplete: true, completedAt: later.addingTimeInterval(4), traceDuration: 4,
            traceTiming: .observed)
        let turns = SessionTraceProjection.make(
            turns: [
                .init(id: "one", title: "First", start: origin, calls: [call("a", 0, duration: 5)]),
                .init(id: "two", title: "Second", start: later, calls: [second]),
            ],
            live: [], agents: [], working: false, connected: true)
        let all = try #require(SessionTraceProjection.combined(turns, gap: 2))
        #expect(all.rows.filter { $0.kind == .turn }.map(\.title) == ["First", "Second"])
        #expect(all.toolCount == 2)
        #expect(
            all.rows.first { $0.id == "tool:session:b" }?.start == origin.addingTimeInterval(7))
        #expect(
            SessionTraceProjection.visible(all.rows, collapsed: [], query: "").filter {
                $0.depth == 0
            }.count == 2)
    }

    @Test func allActivityDoesNotCompressTimeInsideAnOverlappingRequest() throws {
        let intervals: [(String, Double, Double)] = [("a", 0, 60), ("b", 10, 20), ("c", 35, 40), ("d", 100, 110)]
        let turns = intervals.map { id, start, finish in
            let row = SessionTraceRow(
                id: id, kind: .turn, title: id, start: origin + start,
                end: origin + finish, timing: .runtime)
            return SessionTraceTurn(id: id, title: id, start: origin + start, rows: [row])
        }
        let all = try #require(SessionTraceProjection.combined(turns))
        #expect(all.rows.map(\.start) == [origin, origin + 10, origin + 35, origin + 62])
    }

    @Test func allActivityKeepsRunningStepsOnTheRealClock() throws {
        let later = origin.addingTimeInterval(3_600)
        let running = ActiveToolCall(
            id: "b", name: "terminal", input: "", context: "", startedAt: later,
            isComplete: false, traceTiming: .observed)
        let turns = SessionTraceProjection.make(
            turns: [
                .init(id: "one", title: "First", start: origin, calls: [call("a", 0, duration: 5)]),
                .init(id: "two", title: "Second", start: later, calls: [running]),
            ],
            live: [], agents: [], working: true, connected: true)
        let now = later.addingTimeInterval(10)
        let all = try #require(SessionTraceProjection.combined(turns, gap: 2, now: now))
        let row = try #require(all.rows.first { $0.id == "tool:session:b" && $0.active })
        #expect(row.elapsed(at: now) == 10)
        #expect(row.finish(at: now) == row.start?.addingTimeInterval(10))
    }

    @Test func allActivityReusesPriorRowsWithoutRepeatingSharedSteps() throws {
        let first = SessionTraceRow(
            id: "shared", kind: .tool, title: "Earlier action", start: origin, end: origin + 4, timing: .runtime)
        let next = SessionTraceRow(
            id: "last", kind: .tool, title: "Running", start: origin + 30, timing: .runtime, active: true)
        var turns: [SessionTraceTurn] = [
            .init(id: "one", title: "First", start: origin, rows: [first]),
            .init(id: "two", title: "Second", start: origin + 30, rows: [first, next]),
        ]
        let initial = try #require(SessionTraceProjection.combined(turns, reusing: nil, now: origin + 31))
        turns[1].rows[1].result = "New result"
        let reused = try #require(SessionTraceProjection.combined(turns, reusing: initial.prefix, now: origin + 32))
        #expect(reused.turn == SessionTraceProjection.combined(turns, now: origin + 32))
        #expect(reused.turn.rows.map(\.id) == ["shared", "last"])
        #expect(reused.turn.rows.first == initial.turn.rows.first)
        #expect(reused.turn.rows.last?.result == "New result")
    }

    @Test func detailMarkdownFencesToolPayloadsAndKeepsAgentProse() {
        let md = SessionTraceProjection.detailMarkdown
        #expect(md("  ", .input, .tool) == nil)
        #expect(md("Fix the **tests**", .input, .agent) == "Fix the **tests**")
        #expect(md("ls -la", .input, .tool) == "```\nls -la\n```")
        #expect(
            md("mode: patch, patch: *** Begin Patch\n+a", .input, .tool)
                == "```diff\nmode: patch, patch: *** Begin Patch\n+a\n```")
        #expect(md(#"{"output": "ok\n"}"#, .result, .tool) == "```\nok\n```")
        #expect(md(#"{"error": "denied"}"#, .result, .tool) == "```\nError: denied\n```")
        #expect(md("a ``` b", .result, .tool) == "````\na ``` b\n````")
        #expect(md("-x\n+y", .diff, .agent) == "```diff\n-x\n+y\n```")
    }
}
