import Foundation
import Testing

@testable import Herm

struct FactoryWorkflowTests {
    @Test func chatTemplatePreservesInputAndDoesNotFlattenAgentWork() throws {
        let template = FactoryWorkflow.Starter.research.make()
        let run = template.forChat("battery life")
        #expect(template.objective.isEmpty)
        #expect(run.id != template.id)
        #expect(run.objective.contains("battery life"))
        #expect(run.chatPrompt?.contains("citations") == true)
        #expect(template.chatPrompt == nil)
        var assigned = run
        assigned.agent = "owner"
        #expect(assigned.chatPrompt == nil)
        #expect(FactoryWorkflow.Starter.feature.make().forChat("search").chatPrompt == nil)
        for kind in [StudioStep.Kind.approval, .condition] {
            var gated = run
            gated.flow.steps.append(StudioStep(kind: kind, text: "Ask"))
            #expect(gated.chatPrompt == nil)
        }
        #expect(run.forChat("another question").objective.contains("battery life"))
    }

    @Test func changingFirstStepKeepsOtherOwnersAndCustomName() throws {
        var plan = FactoryWorkflow(name: "Release", objective: "Prepare", agent: "author")
        plan.flow.steps = [
            StudioStep(assignee: "qa", kind: .instruction, text: "Test"),
            StudioStep(kind: .instruction, text: "Finish"),
        ]
        plan.changeStep(1, to: 0)
        #expect(plan.objective == "Test")
        #expect(plan.agent == "qa")
        #expect(plan.flow.steps.map(\.assignee) == ["author", "author"])
        plan.changeStep(0, to: nil)
        #expect(plan.objective == "Prepare")
        #expect(plan.name == "Release")
        plan.changeStep(1, to: nil)
        plan.changeStep(0, to: nil)
        #expect(plan.objective == "Prepare")
        #expect(plan.flow.steps.isEmpty)
    }

    @Test func suggestOwnersOnlyFromRosterAndPreserveEdits() throws {
        var draft = try #require(FactoryWorkflow.described("Research options, then review findings, then summarize"))
        draft.flow.steps[1].assignee = "chosen"
        draft.suggestOwners(["a": "Research", "b": "Code review", "c": "Design"], fallback: "c")
        #expect(draft.agent == "a")
        #expect(draft.flow.steps.map(\.assignee) == ["b", "chosen"])
        var ambiguous = FactoryWorkflow(objective: "Review")
        ambiguous.suggestOwners(["a": "Review", "b": "Review"], fallback: "missing")
        #expect(ambiguous.agent.isEmpty)
        ambiguous.suggestOwners(["a": "Review", "b": "Review"], fallback: "b")
        #expect(ambiguous.agent == "b")
    }

    @Test func parallelBranchesJoinAndRestore() throws {
        var draft = FactoryWorkflow(name: "Release", objective: "Plan", agent: "primary")
        draft.flow.steps = [
            StudioStep(alternateAssignee: "qa", kind: .parallel, text: "Review", alternate: "Test"),
            StudioStep(kind: .instruction, text: "Report"),
        ]
        let restored = try JSONDecoder().decode(FactoryWorkflow.self, from: JSONEncoder().encode(draft))
        #expect(restored == draft)
        let stages = try restored.plan(agents: ["primary", "qa"])
        #expect(stages.map(\.parents) == [[], [0], [0], [1, 2]])
        #expect(stages.map(\.agent) == ["primary", "primary", "qa", "primary"])
        #expect(throws: FactoryWorkflow.Invalid.missing) { try restored.plan(agents: ["primary"]) }
        draft.flow.steps[0].alternate = " "
        #expect(throws: FactoryWorkflow.Invalid.incomplete) { try draft.plan(agents: ["primary", "qa"]) }
    }

    @Test func noSilentGateConversion() throws {
        var draft = FactoryWorkflow(name: "Review", objective: "Prepare", agent: "primary")
        for kind in [StudioStep.Kind.condition, .approval] {
            draft.flow.steps = [StudioStep(kind: kind, text: "Check")]
            #expect(throws: FactoryWorkflow.Invalid.unsupported) { try draft.plan(agents: ["primary"]) }
        }
    }

    @Test func refusesMissingEdgesAndWrongOwners() throws {
        let result = FactoryWorkflow.Readback(
            task: .init(id: "report", status: "todo", assignee: "qa", projectID: nil, body: "Test"),
            parents: ["a", "b"])
        #expect(result.matches(id: "report", owner: "qa", project: nil, body: "Test", dependencies: ["b", "a"]))
        #expect(!result.matches(id: "report", owner: "qa", project: nil, body: "Test", dependencies: ["a"]))
        #expect(!result.matches(id: "report", owner: "primary", project: nil, body: "Test", dependencies: ["b", "a"]))
    }
    @Test func startersRequireInputAndAnExplicitAgent() throws {
        for starter in FactoryWorkflow.Starter.allCases {
            var draft = starter.make()
            #expect(draft.id != starter.make().id)
            #expect(draft.agent.isEmpty && draft.objective.isEmpty)
            #expect(throws: FactoryWorkflow.Invalid.self) { try draft.plan(agents: ["owner"]) }
            draft.agent = "owner"
            draft.objective = "Investigate a specific issue"
            let plan = try draft.plan(agents: ["owner"])
            #expect(plan.count >= 2 && plan.allSatisfy { $0.agent == "owner" })
        }
    }
    @Test func partialOrMissingRunsNeverReportSuccess() {
        #expect(FactoryWorkflow.progress(["done", nil]) == "Status unavailable")
        #expect(FactoryWorkflow.progress(["blocked", "running"]) == "Blocked")
        #expect(FactoryWorkflow.progress(["done", "todo"]) == "Waiting")
        #expect(FactoryWorkflow.progress(["done", "done"]) == "Completed")
        #expect(FactoryWorkflow.progress([]) == "Status unavailable")
    }
    @Test func onlyUnchangedTemplatesAreUntouched() {
        for starter in FactoryWorkflow.Starter.allCases {
            var draft = starter.make()
            draft.project = "project"
            #expect(draft.isUntouchedStarter)
            var goal = draft
            goal.objective = "Search"
            #expect(!goal.isUntouchedStarter)
            var owned = draft
            owned.flow.steps[0].assignee = "owner"
            #expect(!owned.isUntouchedStarter)
            draft.flow.steps.removeLast()
            #expect(!draft.isUntouchedStarter)
        }
        #expect(!FactoryWorkflow().isUntouchedStarter)
    }
    @Test func draftsStayScopedAndPreserveOtherEdits() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var one = FactoryWorkflow(name: "First")
        let two = FactoryWorkflow(name: "Second")
        _ = try FactoryWorkflow.updateDraft(one, storage: "a", remove: true, defaults: defaults)
        #expect(defaults.data(forKey: "a.drafts") == nil)
        _ = try FactoryWorkflow.updateDraft(one, storage: "a", defaults: defaults)
        _ = try FactoryWorkflow.updateDraft(two, storage: "a", defaults: defaults)
        one.name = "Updated"
        #expect(try FactoryWorkflow.updateDraft(one, storage: "a", defaults: defaults) == [one, two])
        #expect(try FactoryWorkflow.updateDraft(one, storage: "b", defaults: defaults) == [one])
        #expect(
            try FactoryWorkflow.updateDraft(one, storage: "a", remove: true, defaults: defaults) == [two])
        let invalid = Data([1, 2])
        defaults.set(invalid, forKey: "a.drafts")
        #expect(throws: DecodingError.self) {
            _ = try FactoryWorkflow.updateDraft(two, storage: "a", defaults: defaults)
        }
        #expect(defaults.data(forKey: "a.drafts") == invalid)
    }
    @Test func describedDraftKeepsConstraintsAndRequiresAssignment() throws {
        let request = "Read the notes then summarize the feedback then list open questions"
        let value = try #require(FactoryWorkflow.described(request))
        #expect(value.sourceRequest == request)
        #expect(value.objective == "Read the notes")
        #expect(value.flow.steps.map(\.text) == ["summarize the feedback", "list open questions"])
        #expect(value.agent.isEmpty && value.project == nil)
        #expect(throws: FactoryWorkflow.Invalid.self) { try value.plan(agents: ["bot"]) }
        #expect(FactoryWorkflow.described("  ") == nil)
        let constrained = try #require(
            FactoryWorkflow.described("Review the diff then wait for approval before publishing"))
        #expect(constrained.needsManualPlan == true)
        #expect(constrained.objective.isEmpty && constrained.flow.steps.isEmpty)
        let conditional = try #require(FactoryWorkflow.described("Read the report. If valid, file it. Otherwise stop."))
        #expect(conditional.needsManualPlan == true)
        #expect(try JSONDecoder().decode(FactoryWorkflow.self, from: JSONEncoder().encode(value)) == value)
    }

    @Test func onlyClosedRunsStopRefreshing() {
        #expect(FactoryWorkflow.isFinished(["done", "archived", "cancelled"]))
        #expect(!FactoryWorkflow.isFinished(["done", "failed"]))
        #expect(!FactoryWorkflow.isFinished(["done", nil]))
    }

    @MainActor @Test func savingANewChatKeepsItsWorkflowProgress() throws {
        let suite = "ChatWorkflows.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = ChatWorkflows()
        let run = Data("run".utf8)
        state.recordLatest(run, scope: "store.chat.new.a", defaults: defaults)
        state.recordLatest(run, scope: "store.chat.new.b", defaults: defaults)
        state.selection = .init(scope: "store.chat.new.a", draft: FactoryWorkflow())
        state.bind(unsaved: "new.a", to: "saved", defaults: defaults)
        #expect(defaults.data(forKey: "store.chat.saved.latest") == run)
        #expect(defaults.data(forKey: "store.chat.new.a.latest") == nil)
        #expect(defaults.data(forKey: "store.chat.new.b.latest") == run)
        #expect(state.selection?.scope == "store.chat.saved")
        // A launch that began before the chat was saved finishes in the saved chat.
        let late = Data("late".utf8)
        state.recordLatest(late, scope: "store.chat.new.a", defaults: defaults)
        #expect(defaults.data(forKey: "store.chat.saved.latest") == late)
    }
}
