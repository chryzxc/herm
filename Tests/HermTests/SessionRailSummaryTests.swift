import Foundation
import Testing

@testable import Herm

@MainActor
private final class SummaryRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        method == "session.resume" ? ["session_id": params["session_id"] ?? "", "messages": []] : [:]
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
}

@Suite @MainActor
struct SessionRailSummaryTests {
    @Test func automaticOrderPrioritizesLiveWorkAndKeepsAttentionFirst() {
        var summary = SessionRailSummary()
        summary.subagents = [.init(id: "a", name: "Builder", goal: "Build", status: "running")]
        summary.plan = .init(sessionID: "session", items: [.init(content: "Test", status: "pending")])
        #expect(
            SessionOverviewSection.order(saved: "", summary: summary).prefix(3) == [.attention, .subagents, .tasks])
        summary.plan = .init(sessionID: "session", items: [.init(content: "Test", status: "in_progress")])
        #expect(
            SessionOverviewSection.order(saved: "", summary: summary).prefix(3) == [.attention, .tasks, .subagents])
        summary.subagents = []
        #expect(SessionOverviewSection.order(saved: "", summary: summary) == SessionOverviewSection.allCases)
    }

    @Test func customOrderRoundTripsAndRecoversFromUnknownAndDuplicateSections() {
        var order = SessionOverviewSection.order(saved: "changes,changes,old,outputs,attention", summary: .init())
        #expect(order.prefix(3) == [.attention, .changes, .outputs])
        #expect(Set(order) == Set(SessionOverviewSection.allCases))
        #expect(order.count == SessionOverviewSection.allCases.count)
        SessionOverviewSection.move(.changes, by: -1, in: &order)
        SessionOverviewSection.move(.outputs, by: -1, in: &order)
        #expect(order.prefix(3) == [.attention, .outputs, .changes])
        let saved = order.map(\.rawValue).joined(separator: ",")
        #expect(SessionOverviewSection.order(saved: saved, summary: .init()) == order)
        #expect(SessionOverviewSection.order(saved: "", summary: .init()) == SessionOverviewSection.allCases)
    }

    private func model() -> DockModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: "rail-summary-\(UUID())")!, initialSessionID: "session",
            botActivityFileURL: root.appendingPathComponent("bots.json"), rpcClient: SummaryRPC())
        model.sessionProfileID = "profile"
        return model
    }

    private func output(_ session: String = "session", profile: String = "profile") -> ArtifactRecord {
        .init(value: "/tmp/report.md", sessionID: session, sessionTitle: "Session", timestamp: .now, profileID: profile)
    }

    @Test func emptySessionOmitsSummarySections() {
        let summary = SessionRailSummary.make(
            model: model(), repositoryPath: nil, repository: .empty, outputsError: nil)
        #expect(summary.isEmpty)
    }

    @Test func cachedWorkspaceCannotFollowSessionOrProfileSwitches() {
        let workspace = WorkspaceIdentity.session(profileID: "profile", sessionID: "session")
        let cached = SessionRepositoryPathCache(workspace: workspace, path: "/tmp/project")
        #expect(cached.path(for: workspace) == "/tmp/project")
        #expect(cached.path(for: WorkspaceIdentity.session(profileID: "profile", sessionID: "other")) == nil)
        #expect(cached.path(for: WorkspaceIdentity.session(profileID: "other", sessionID: "session")) == nil)
        #expect(cached.path(for: WorkspaceIdentity.session(profileID: "profile", sessionID: nil)) == nil)
    }

    @Test func scopesPlanOutputsAndWorkspaceToTheSelectedSession() {
        let model = model()
        model.todoPlan = .init(sessionID: "another", items: [.init(content: "Other task", status: "pending")])
        let repository = RepositorySnapshot(
            path: "/tmp/other", branch: "other-branch", changedFiles: 1, latestCommit: "Other commit",
            isGitRepository: true)
        let summary = SessionRailSummary.make(
            model: model, repositoryPath: "/tmp/project", repository: repository,
            outputs: .init(
                owner: output().scopedSessionID, records: [output(), output("another"), output(profile: "another")]),
            outputsError: nil)
        #expect(summary.plan == nil)
        #expect(summary.outputs.count == 1)
        #expect(summary.workspace?.path == "/tmp/project")
        #expect(summary.workspace?.branch == nil)
        #expect(summary.workspace?.latestCommit == nil)

        model.todoPlan = .init(sessionID: "session", items: [.init(content: "Current task", status: "in_progress")])
        let current = SessionRailSummary.make(
            model: model, repositoryPath: "/tmp/other", repository: repository, outputsError: nil)
        #expect(current.plan?.current?.content == "Current task")
        #expect(current.workspace?.branch == "other-branch")
    }

    @Test func attentionDisappearsWhenRequestsAreResolvedAndPinsUseCanonicalData() {
        let model = model()
        model.approvalTitle = "Run command"
        model.approvalText = "swift test"
        model.clarificationQuestion = "Which target?"
        model.status = .needsClarification
        model.pinnedMessages = [.init(rowID: 4, uid: "pin", role: "assistant", preview: "Decision")]
        func summary() -> SessionRailSummary {
            .make(model: model, repositoryPath: nil, repository: .empty, outputsError: nil)
        }
        #expect(summary().attention.map(\.id) == ["approval", "question"])
        #expect(summary().pins == model.pinnedMessages)
        model.approvalText = nil
        model.status = .idle
        #expect(summary().attention.isEmpty)
    }

    @Test func backgroundProcessesShowAndCountOnlyRunningOnes() {
        let model = model()
        let empty = SessionRailSummary.make(
            model: model, repositoryPath: nil, repository: .empty, outputsError: nil)
        #expect(empty.isEmpty)
        let summary = SessionRailSummary.make(
            model: model, repositoryPath: nil, repository: .empty, outputsError: nil,
            processes: [
                .init(
                    id: "proc_1", name: "sh lane.sh 1", state: "running", detail: nil, latestOutput: "LANE 1 · build"),
                .init(id: "proc_2", name: "sh lane.sh 2", state: "exited", detail: nil),
            ])
        #expect(!summary.isEmpty)
        #expect(summary.processes.map(\.id) == ["proc_1", "proc_2"])
        #expect(summary.runningProcessCount == 1)
    }

    @Test func detachedLiveActivityCannotSeedAnotherSessionsPullRequests() {
        let model = model()
        let call = ActiveToolCall(
            id: "old-tool", name: "terminal", input: "gh pr view", context: "", startedAt: .now,
            result: "https://github.com/owner/repo/pull/8", isComplete: true)
        let message = ChatMessage(role: .hermes, text: "")
        model.messages = [message]
        model.streamingMessageID = message.id
        model.streamingMessageSessionID = model.sessionID
        model.streamingTurnActivity = [call]
        #expect(SessionPullRequestReferences.liveActivity(model: model) == [call])
        model.streamingMessageSessionID = "other"
        #expect(SessionPullRequestReferences.liveActivity(model: model).isEmpty)
        model.streamingMessageSessionID = model.sessionID
        model.messages = []
        #expect(SessionPullRequestReferences.liveActivity(model: model).isEmpty)
        model.messages = [message]
        model.streamingMessageID = nil
        #expect(SessionPullRequestReferences.liveActivity(model: model).isEmpty)
        model.streamingMessageID = message.id
        model.sessionID = nil
        model.streamingMessageSessionID = nil
        #expect(SessionPullRequestReferences.liveActivity(model: model).isEmpty)
    }

    @Test func switchingProfilesCannotReuseAnySummaryFromTheSameSessionID() async {
        let model = model()
        model.todoPlan = .init(sessionID: "session", items: [.init(content: "Old task", status: "pending")])
        let current = HermesSession(
            id: "session", profileID: "profile", title: "Current", preview: "", startedAt: nil, messageCount: 0,
            source: "test")
        #expect(await model.resumeSession(current, reportFailure: true))
        #expect(model.todoPlan?.items.first?.content == "Old task")
        model.approvalText = "Old approval"
        model.clarificationQuestion = "Old question"
        model.status = .needsClarification
        model.pinnedMessages = [.init(rowID: 4, uid: "pin", role: "assistant", preview: "Old decision")]
        model.valuePrompt = .from(payload: ["request_id": "old", "method": "vault.code", "site": "Old site"])
        let next = HermesSession(
            id: "session", profileID: "other", title: "Other", preview: "", startedAt: nil, messageCount: 0,
            source: "test")
        #expect(await model.resumeSession(next, reportFailure: true))
        let summary = SessionRailSummary.make(
            model: model, repositoryPath: nil, repository: .empty,
            outputs: .init(owner: output().scopedSessionID, records: [output()]), outputsError: nil)
        #expect(summary.isEmpty)
        #expect(model.todoPlan == nil)
    }

    @Test func restoringOrUnselectedSessionsDoNotRenderSummaries() {
        let model = model()
        model.approvalText = "Previous approval"
        model.isRestoringSession = true
        func summary() -> SessionRailSummary {
            .make(
                model: model, repositoryPath: "/tmp/project", repository: .empty,
                outputs: .init(owner: output().scopedSessionID, records: [output()]), outputsError: nil
            )
        }
        #expect(summary().isEmpty)
        model.isRestoringSession = false
        model.sessionID = nil
        model.sessionStorageID = nil
        #expect(summary().isEmpty)
    }

    @Test func backgroundSessionEventsCannotReplaceTheSelectedSummary() {
        let model = model()
        model.todoPlan = .init(sessionID: "session", items: [.init(content: "Current task", status: "pending")])
        model.pinnedMessages = [.init(rowID: 4, uid: "pin", role: "assistant", preview: "Current decision")]
        let currentOutput = output()
        let outputs = SessionRailSummary.Outputs(owner: currentOutput.scopedSessionID, records: [currentOutput])
        func summary() -> SessionRailSummary {
            .make(model: model, repositoryPath: nil, repository: .empty, outputs: outputs, outputsError: nil)
        }
        let selected = summary()
        for (type, payload): (String, [String: Any]) in [
            ("approval.request", ["request_id": "foreign-approval", "command": "Foreign command"]),
            ("clarification.request", ["request_id": "foreign-question", "question": "Foreign question"]),
            ("prompt.request", ["request_id": "foreign-value", "method": "vault.code", "site": "Foreign site"]),
            ("todo.updated", ["todos": [["content": "Foreign task", "status": "in_progress"]]]),
        ] {
            model.receiveGatewayEvent(type, params: ["session_id": "other", "profile": "profile", "payload": payload])
            #expect(summary() == selected)
        }
    }

    @Test func failedOutputRefreshRetainsPreviousDataAndSwitchingClearsIt() async {
        let outputs = SessionRailOutputsModel()
        let session = HermesSession(
            id: "session", profileID: "profile", title: "Session", preview: "", startedAt: nil, messageCount: 1,
            source: HermesFeatureIDs.sessionSource)
        await outputs.refresh(session: session) { _, _ in
            .init(sessionID: "session", profileID: "profile", records: [output()], error: nil)
        }
        #expect(outputs.snapshot?.records.count == 1)
        await outputs.refresh(session: session) { previous, invalidated in
            #expect(previous?.records.count == 1)
            #expect(!invalidated)
            return .init(sessionID: "session", profileID: "profile", records: [], error: "Unavailable")
        }
        #expect(outputs.snapshot?.records.count == 1)
        #expect(outputs.error == "Unavailable")
        let other = HermesSession(
            id: "other", profileID: "profile", title: "Other", preview: "", startedAt: nil, messageCount: 0,
            source: HermesFeatureIDs.sessionSource)
        await outputs.refresh(session: other) { previous, _ in
            #expect(previous == nil)
            return .init(sessionID: "other", profileID: "profile", records: [], error: nil)
        }
        #expect(outputs.snapshot?.records.isEmpty == true && outputs.error == nil && !outputs.isRefreshing)
    }

    @Test func lateOutputResponseCannotReplaceTheNewSessionsData() async {
        let outputs = SessionRailOutputsModel()
        let first = HermesSession(
            id: "session", profileID: "profile", title: "First", preview: "", startedAt: nil, messageCount: 1,
            source: HermesFeatureIDs.sessionSource)
        let next = HermesSession(
            id: "next", profileID: "profile", title: "Next", preview: "", startedAt: nil, messageCount: 1,
            source: HermesFeatureIDs.sessionSource)
        var continuation: CheckedContinuation<ArtifactIndexLoader.SessionResult, Never>?
        let delayed = Task {
            await outputs.refresh(session: first) { _, _ in
                await withCheckedContinuation { continuation = $0 }
            }
        }
        while continuation == nil { await Task.yield() }
        await outputs.refresh(session: next) { _, _ in
            .init(sessionID: "next", profileID: "profile", records: [output("next")], error: nil)
        }
        continuation?.resume(
            returning: .init(sessionID: "session", profileID: "profile", records: [output()], error: nil))
        await delayed.value
        #expect(outputs.snapshot?.records.map(\.sessionID) == ["next"])
    }

    @Test func subagentsMergeLiveOverHistoryNewestFirst() {
        let old = HermesSubagent(
            id: "a", goal: "Audit", status: "completed", startedAt: .init(timeIntervalSince1970: 1))
        let stale = HermesSubagent(
            id: "b", goal: "Build", status: "running", startedAt: .init(timeIntervalSince1970: 2))
        let live = HermesSubagent(id: "b", goal: "Build", status: "failed", startedAt: .init(timeIntervalSince1970: 2))
        let model = model()
        model.sessionAgents = [old, stale]
        model.activeSubagents = [live]
        let summary = SessionRailSummary.make(
            model: model, repositoryPath: nil, repository: .empty, outputsError: nil)
        #expect(summary.subagents.map(\.id) == ["b", "a"])
        #expect(summary.subagents.first?.status == "failed")
        #expect(summary.runningSubagentCount == 0)
        #expect(!summary.isEmpty)
    }

    @Test func restoredRunningSubagentIsNotCompletedBeforeLiveStatusReturns() {
        let model = model()
        func summary() -> SessionRailSummary {
            .make(model: model, repositoryPath: nil, repository: .empty, outputsError: nil)
        }
        func event(_ type: String) {
            model.receiveGatewayEvent(
                type,
                params: [
                    "session_id": "session", "profile": "profile",
                    "payload": ["subagent_id": "worker", "name": "Builder", "goal": "Build the feature"],
                ])
        }
        event("subagent.start")
        #expect(summary().subagents.first?.status == "running")
        #expect(summary().runningSubagentCount == 1)
        model.cacheAgentState(for: "session")
        #expect(model.restoreAgentState(for: "session"))
        #expect(model.activeSubagents.isEmpty)
        #expect(model.sessionAgents.first?.status == "running")
        #expect(summary().subagents.first?.status == "stale")
        #expect(summary().runningSubagentCount == 0)
        event("subagent.progress")
        #expect(summary().subagents.first?.status == "running")
        #expect(summary().runningSubagentCount == 1)
        event("subagent.complete")
        #expect(summary().subagents.first?.status == "complete")
        #expect(summary().runningSubagentCount == 0)
    }

    @Test func disappearedWorkersRemainStaleAndTerminalHistoryIsPreserved() {
        let model = model()
        let worker = HermesSubagent(id: "worker", goal: "Build", status: "running")
        model.sessionAgents =
            [worker]
            + ["complete", "failed", "interrupted", "unknown"].map {
                HermesSubagent(id: $0, goal: $0, status: $0)
            }
        model.activeSubagents = DockModel.reconciledLiveAgents(
            authoritative: [], current: [worker], synthesizedIDs: [])
        let summary = SessionRailSummary.make(
            model: model, repositoryPath: nil, repository: .empty, outputsError: nil)
        let statuses = Dictionary(uniqueKeysWithValues: summary.subagents.map { ($0.id, $0.status) })
        #expect(statuses["worker"] == "stale")
        #expect(statuses["unknown"] == "stale")
        #expect(statuses["complete"] == "complete")
        #expect(statuses["failed"] == "failed")
        #expect(statuses["interrupted"] == "interrupted")
        #expect(summary.runningSubagentCount == 0)
    }

    @Test func checkpointsFromAnotherSessionAreDropped() {
        let checkpoints = [
            RestoreCheckpoint(sessionID: "session", hash: "abc")!,
            RestoreCheckpoint(sessionID: "other", hash: "def")!,
        ]
        let summary = SessionRailSummary.make(
            model: model(), repositoryPath: nil, repository: .empty, outputsError: nil,
            checkpoints: checkpoints)
        #expect(summary.checkpoints.map(\.hash) == ["abc"])
    }
}
