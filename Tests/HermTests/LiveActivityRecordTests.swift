import Foundation
import Testing

@testable import Herm

@MainActor
@Suite(.serialized)
struct LiveActivityRecordTests {
    private func model() -> DockModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: "live-activity-\(UUID())")!, initialSessionID: "session",
            botActivityFileURL: root.appendingPathComponent("bots.json"))
        model.sessionProfileID = "profile"
        return model
    }

    private func send(_ model: DockModel, _ type: String, _ payload: [String: Any], session: String = "session") {
        model.receiveGatewayEvent(type, params: ["session_id": session, "profile": "profile", "payload": payload])
    }

    @Test func unrelatedCallsSkipHistoryButStoredSpawnStillLinks() {
        let model = model()
        model.sessionAgents = (0..<500).map {
            HermesSubagent(id: "w\($0)", goal: "Review", status: "complete")
        }
        let calls = (0..<20).map {
            ActiveToolCall(id: "c\($0)", name: "read_file", input: "", context: "", startedAt: .now, isComplete: true)
        }
        #expect(model.workers(for: calls).isEmpty)
        model.sessionAgents[499].spawnCallID = "c19"
        #expect(model.workers(for: calls)["c19"]?.first?.id == "w499")
        model.activeSubagents = [HermesSubagent(id: "w499", goal: "Live", status: "running")]
        #expect(model.workers(for: calls).isEmpty)
    }

    @Test func workerStaysUnderTheCallThatStartedIt() {
        let model = model()
        model.synthesizeSubagent(toolCallID: "call", args: ["goal": "Build the feature"])
        #expect(model.spawnedWorkers(for: ["call"])["call"]?.count == 1)
        for type in ["subagent.start", "subagent.progress", "subagent.complete"] {
            send(model, type, ["subagent_id": "worker", "goal": "Build the feature"])
            #expect(model.spawnedWorkers(for: ["call"])["call"]?.map(\.id) == ["worker"])
        }
        #expect(model.spawnedWorkers(for: ["call"])["call"]?.first?.status == "complete")
        #expect(model.spawnedWorkers(for: ["other"]).isEmpty)
    }

    @Test func equalGoalsFromTwoCallsAreNeverGuessed() {
        let model = model()
        model.synthesizeSubagent(toolCallID: "one", args: ["goal": "Audit"])
        model.synthesizeSubagent(toolCallID: "two", args: ["goal": "Audit"])
        send(model, "subagent.start", ["subagent_id": "a", "goal": "Audit"])
        send(model, "subagent.start", ["subagent_id": "b", "goal": "Audit"])
        #expect(model.spawnedWorkers(for: ["one", "two"]).isEmpty)
        #expect(Set(model.displayedSubagents.map(\.id)) == ["a", "b"])
    }

    @Test func restoredWorkerKeepsItsStepAndIsListedOnce() {
        let goals = ["Improve the rules", "Rebuild the street"]
        for restoresPair in [false, true] {
            let model = model()
            model.synthesizeSubagent(toolCallID: "call", args: ["tasks": goals.map { ["goal": $0] }])
            if restoresPair {
                // Saved before the link was found: both identities are in the history.
                for (index, goal) in goals.enumerated() {
                    model.sessionAgents.append(HermesSubagent(id: "sa-\(index)", goal: goal, status: "running"))
                }
            }
            model.cacheAgentState(for: "session")
            #expect(model.restoreAgentState(for: "session"))
            if !restoresPair {
                for (index, goal) in goals.enumerated() {
                    send(model, "subagent.progress", ["subagent_id": "sa-\(index)", "goal": goal])
                }
            }
            #expect(Set(model.sessionAgents.map(\.id)) == ["sa-0", "sa-1"])
            #expect(Set(model.spawnedWorkers(for: ["call"])["call"]?.map(\.id) ?? []) == ["sa-0", "sa-1"])
        }
    }

    /// A chat opened after its workers started has only the stored calls and the live workers.
    private func storedCalls(_ results: [(id: String, result: [String: Any])]) throws -> [ActiveToolCall] {
        var rows: [[String: Any]] = [["role": "user", "text": "Go"]]
        for (id, result) in results {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            rows.append(["role": "tool", "tool_call_id": id, "tool_name": "delegate_task", "content": text])
        }
        rows.append(["role": "assistant", "text": "Running"])
        return DockModel.parseMessages(rows).messages.flatMap(\.activity)
    }

    @Test func chatOpenedLateLinksWorkersByReportedID() throws {
        let model = model()
        model.sessionAgents = ["a", "b", "c"].map { HermesSubagent(id: $0, goal: "Audit", status: "running") }
        let calls = try storedCalls([
            ("one", ["status": "dispatched", "goals": ["Audit"], "subagent_ids": ["a"]]),
            ("two", ["status": "dispatched", "goals": ["Audit", "Audit"], "subagent_ids": [NSNull(), "b"]]),
            ("gone", ["status": "dispatched", "goals": ["Audit"], "subagent_ids": ["missing"]]),
        ])
        #expect(model.workers(for: calls).mapValues { $0.map(\.id) } == ["one": ["a"], "two": ["b"]])
    }

    @Test func olderHermesLinksOnlyAnUnmistakableAssignment() throws {
        let model = model()
        model.sessionAgents = [("a", "Lane 1"), ("b", "Audit"), ("c", "Audit")].map {
            HermesSubagent(id: $0.0, goal: $0.1, status: "running")
        }
        let calls = try storedCalls([
            ("one", ["status": "dispatched", "goals": ["Lane 1"]]),
            ("two", ["status": "dispatched", "goals": ["Audit"]]),
        ])
        #expect(model.workers(for: calls).mapValues { $0.map(\.id) } == ["one": ["a"]])
    }

    @Test func gatewayWithoutDelegationStatusListsItsLiveWorkers() async throws {
        let client = SubagentListClient()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: "live-activity-\(UUID())")!, initialSessionID: "session",
            botActivityFileURL: root.appendingPathComponent("bots.json"), rpcClient: client)
        defer { model.shutdown() }
        model.sessionProfileID = "profile"
        model.sessionAgents = [
            HermesSubagent(id: "a", goal: "Lane 1", status: "running", latestActivity: "swift build")
        ]
        for expected in [["delegation.status", "subagent.list"], ["subagent.list"]] {
            client.methods = []
            model.performDelegationStatusRefresh()
            for _ in 0..<500 where model.isRefreshingDelegationStatus { await Task.yield() }
            #expect(client.methods == expected)
            #expect(Set(model.activeSubagents.map(\.id)) == ["a", "b"])
        }
        #expect(client.listParams["session_id"] as? String == "session")
        #expect(client.listParams["profile"] as? String == "profile")
        #expect(model.activeSubagents.first { $0.id == "a" }?.latestActivity == "swift build")
        #expect(model.activeSubagents.first { $0.id == "a" }?.toolCount == 4)
    }

    @Test func stoppedAndSteeredWorkersShowOnTheirStep() throws {
        let model = model()
        send(model, "subagent.start", ["subagent_id": "sa-1", "goal": "Rebuild the street"])
        for (id, action, worker) in [
            ("a", "steer", "sa-1"), ("b", "stop", "sa-1"), ("c", "stop", "sa-gone"), ("d", "list", "sa-1"),
        ] {
            send(
                model, "tool.start",
                ["tool_id": id, "name": "delegate_task", "args": ["action": action, "subagent_id": worker]])
        }
        let calls = model.activeToolCalls
        let workers = model.workers(for: calls)
        #expect(Set(workers.keys) == ["a", "b"])
        #expect(workers["a"]?.map(\.id) == ["sa-1"])
        #expect(Set(SubagentWorkerList.placed(workers, in: calls).keys) == ["a"])
        #expect(SubagentWorkerList.managedTitle(try #require(calls.first { $0.id == "a" })) == "Steer subagent")
        #expect(model.sessionAgents.count == 1)
    }

    @Test func toolProgressAndRiskStayOnTheirCall() {
        let model = model()
        send(model, "tool.start", ["tool_id": "t", "name": "terminal", "args": ["command": "ls"]])
        send(model, "tool.progress", ["tool_id": "t", "percent": 140, "message": "Copying"])
        send(model, "tool.output_risk", ["tool_id": "t", "risk": "high", "findings": ["prompt_injection"]])
        send(model, "tool.progress", ["tool_id": "missing", "percent": 5])
        let call = model.activeToolCalls.first { $0.id == "t" }
        #expect(call?.progress?.label == "100% · Copying")
        #expect(call?.outputRisk?.detail == "Hermes rated this output high risk: prompt injection.")
        #expect(model.activeToolCalls.count == 1)
        #expect(ToolOutputRisk(payload: ["risk": "low"]) == nil)
    }

    @Test func resultNoteMatchesLiveAndAfterReload() throws {
        let long = String(repeating: "x", count: 6000)
        let cases: [(String, [String: Any], String?, Bool)] = [
            ("web_search", ["data": ["web": [["url": "a"], ["url": "b"]]]], "2 results", false),
            ("web_extract", ["results": [["content": long]]], "1 page", false),
            ("skill_manage", ["success": true, "message": "Skill 'a' created."], "Skill 'a' created.", false),
            ("terminal", ["output": long, "exit_code": 2], "Exit code 2", true),
            ("terminal", ["output": "ok", "exit_code": 0], nil, false),
            ("search_files", ["total_count": 1], "1 match", false),
            ("search_files", ["total_count": 50, "total_count_is_lower_bound": true], "50+ matches", false),
            ("read_file", ["content": "a", "total_lines": 240], "240 lines", false),
        ]
        for (name, result, note, failed) in cases {
            let model = model()
            send(model, "tool.start", ["tool_id": "t", "name": name, "args": [:] as [String: Any]])
            send(model, "tool.complete", ["tool_id": "t", "name": name, "result": result])
            let live = try #require(model.activeToolCalls.first { $0.id == "t" })
            let text = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            let rows: [[String: Any]] = [
                ["role": "user", "text": "Go"],
                ["role": "tool", "tool_call_id": "t", "tool_name": name, "content": text],
                ["role": "assistant", "text": "Done"],
            ]
            let stored = try #require(DockModel.parseMessages(rows).messages.flatMap(\.activity).first)
            for call in [live, stored] {
                #expect(call.resultNote == note, "\(name)")
                #expect(call.didFail == failed, "\(name)")
            }
        }
    }

    @Test func clearedNoticeLeavesTheChat() {
        let model = model()
        send(model, "notification.show", ["key": "disk", "text": "Disk is almost full", "level": "warning"])
        #expect(model.messages.contains { $0.text == "Disk is almost full" })
        send(model, "notification.clear", ["key": "other"])
        #expect(model.messages.contains { $0.text == "Disk is almost full" })
        send(model, "notification.clear", ["key": "disk"])
        #expect(!model.messages.contains { $0.text == "Disk is almost full" })
    }

    @Test func storedPluginCardShowsItsOwnWords() {
        let metadata = """
            {"display_text": "Deploy finished", "plugin_card": {"plugin_id": "deployer", "card_id": "1"}}
            """
        let rows = TranscriptHistoryPaging.displayRows(fromStoredRows: [
            [
                "id": 1, "role": "user", "content": "[deployer posted a card 0a1b]", "display_kind": "plugin_card",
                "display_metadata": metadata,
            ]
        ])
        let message = DockModel.parseMessages(rows).messages.first
        #expect(message?.text == "Deploy finished")
        #expect(message?.systemEvent?.label == "Deployer")
    }

    @Test func goalAndLoopRecordsNeedCurrentOwnedState() throws {
        let model = model()
        let control: [String: Any] = [
            "goal": [
                "title": "Ship it", "status": "active", "turns_used": 2, "max_turns": 10, "subgoals": ["Test"],
            ],
            "loop": NSNull(), "heartbeat": NSNull(), "revision": "1",
        ]
        model.applySessionControlEvent(["control": control], sessionID: "session")
        let goal = try #require(model.currentSessionControl?.goal)
        let record = RichHostActionRouter.ResolvedRecord(goal: goal)
        #expect(record.status == .running)
        #expect(record.facts == ["2 of 10 turns", "1 subgoal"])
        #expect(model.currentSessionControl?.loop == nil)
        model.sessionControlStale = true
        #expect(model.currentSessionControl == nil)
        model.sessionControlStale = false
        model.sessionControlOwner = "profile|another"
        #expect(model.currentSessionControl == nil)
    }

    @Test func recordsReportFailureAndUnknownStateHonestly() {
        func state(_ status: String) -> DockStatusIconState? {
            RichHostActionRouter.ResolvedRecord(subagent: HermesSubagent(id: "a", goal: "Audit", status: status)) {}
                .status
        }
        #expect(state("failed") == .failed)
        #expect(state("interrupted") == .closed)
        #expect(state("stale") == .unknown)
        #expect(state("running") == .running)
        let bot = BotActivityRecord(
            originSessionID: "session", botID: "builder", botName: "Builder", summary: "Fix it", state: .failed)
        #expect(RichHostActionRouter.ResolvedRecord(bot: bot).status == .failed)
    }
}

@MainActor
private final class SubagentListClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var methods: [String] = []
    var listParams: [String: Any] = [:]
    func connect() async throws {}
    func close() {}
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "delegation.status":
            methods.append(method)
            throw NSError(domain: "Hermes", code: 1, userInfo: ["HermesRPCCode": NSNumber(value: -32601)])
        case "subagent.list":
            methods.append(method)
            listParams = params
            return [
                "subagents": ["a", "b"].map {
                    [
                        "subagent_id": $0, "goal": "Lane 1", "status": "running", "tool_count": 4,
                        "last_tool": "terminal",
                    ] as [String: Any]
                }
            ]
        default: return [:]
        }
    }
}
