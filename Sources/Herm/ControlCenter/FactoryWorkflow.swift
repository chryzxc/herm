import Foundation

struct FactoryWorkflow: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var objective = ""
    var agent = ""
    var project: String?
    var flow = StudioFlow()
    var sourceRequest: String?

    func forChat(_ input: String) -> Self {
        var copy = self
        copy.id = UUID()
        let request = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return copy }
        if request == sourceRequest || request == objective || objective.hasSuffix("\n\nRequest: " + request) {
            return copy
        }
        if objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.objective = Starter(rawValue: name) == nil ? request : "\(name): \(request)"
        } else {
            copy.objective += "\n\nRequest: " + request
        }
        return copy
    }

    // Only plain sequential instructions can run as a normal chat turn.
    var chatPrompt: String? {
        guard agent.isEmpty, project == nil, !needsManualPlan,
            flow.steps.allSatisfy({ $0.kind == .instruction && $0.assignee.isEmpty }),
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let steps = ([objective] + flow.steps.map(\.text)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !steps.contains("") else { return nil }
        return "Workflow: \(name)\n"
            + steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    // The interpreter’s AI summaries are for display. Only use its verbatim parser for runnable drafts.
    var needsManualPlan: Bool {
        guard let sourceRequest else { return false }
        return sourceRequest.contains(
            /\b(if|unless|otherwise|else|when|until|before|after|approval|approve|approved|parallel|simultaneously|whenever|every|schedule|ask me|wait for|only|never|not|don['’]t)\b/
                .ignoresCase())
    }

    static func described(_ source: String) -> Self? {
        let input = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 6000, let outline = AutomationWorkflow.instructionPlan(input) else {
            return nil
        }
        var draft = Self(sourceRequest: input)
        guard !draft.needsManualPlan, outline.condition.isEmpty, let first = outline.actions.first else { return draft }
        draft.name = String(first.prefix(64))
        draft.objective = first
        draft.flow.steps = outline.actions.dropFirst().map { StudioStep(kind: .instruction, text: $0) }
        return draft
    }

    // Suggestions only: match the leading action against visible profile descriptions.
    mutating func suggestOwners(_ roster: [String: String], fallback: String) {
        func owner(_ request: String) -> String {
            guard let action = request.lowercased().split(whereSeparator: { !$0.isLetter }).first else { return "" }
            let matches = roster.filter { _, role in
                role.lowercased().split(whereSeparator: { !$0.isLetter }).contains(action)
            }
            if matches.count == 1, let match = matches.first { return match.key }
            return roster[fallback] == nil ? "" : fallback
        }
        if agent.isEmpty { agent = owner(objective) }
        for i in flow.steps.indices where flow.steps[i].kind == .instruction && flow.steps[i].assignee.isEmpty {
            flow.steps[i].assignee = owner(flow.steps[i].text)
        }
    }

    // The first instruction owns the fallback agent for the rest of the plan.
    mutating func changeStep(_ index: Int, to destination: Int?) {
        guard !flow.steps.isEmpty, flow.steps.allSatisfy({ $0.kind == .instruction }),
            (0...flow.steps.count).contains(index), destination != index
        else { return }
        var rows = [StudioStep(assignee: agent, kind: .instruction, text: objective)] + flow.steps
        if index == 0 || destination == 0 {
            for i in rows.indices where rows[i].assignee.isEmpty { rows[i].assignee = agent }
        }
        let removed = rows.remove(at: index)
        if let destination {
            guard (0...rows.count).contains(destination) else { return }
            rows.insert(removed, at: destination)
        }
        let first = rows.removeFirst()
        if sourceRequest != nil && name == String(objective.prefix(64)) { name = String(first.text.prefix(64)) }
        objective = first.text
        agent = first.assignee
        flow.steps = rows
    }

    static func updateDraft(
        _ draft: FactoryWorkflow, storage: String, remove: Bool = false,
        defaults: UserDefaults = .standard
    ) throws -> [FactoryWorkflow] {
        let key = storage + ".drafts"
        var values =
            try defaults.data(forKey: key).map {
                try JSONDecoder().decode([FactoryWorkflow].self, from: $0)
            } ?? []
        if remove ? !values.contains(where: { $0.id == draft.id }) : values.first == draft { return values }
        values.removeAll { $0.id == draft.id }
        if !remove { values.insert(draft, at: 0) }
        defaults.set(try JSONEncoder().encode(values), forKey: key)
        return values
    }

    enum Starter: String, CaseIterable {
        case fix = "Fix a bug"
        case feature = "Build a feature"
        case review = "Review a pull request"
        case research = "Research a topic"
        case report = "Write a report"
        case compare = "Compare products"
        case meeting = "Prepare a meeting"
        case briefing = "Daily briefing"
        case document = "Review a document"

        var prompt: String {
            switch self {
            case .fix: "Which bug should the first agent investigate?"
            case .feature: "What should the first agent plan?"
            case .review: "Which pull request should the first agent inspect?"
            case .research: "What question should the first agent research?"
            case .report: "Which sources should the first agent gather?"
            case .compare: "Which products and criteria should the first agent research?"
            case .meeting: "What meeting should the first agent gather context for?"
            case .briefing: "Which updates should the first agent collect?"
            case .document: "Which document should the first agent read?"
            }
        }
        func make() -> FactoryWorkflow {
            var draft = FactoryWorkflow(name: rawValue)
            func next(_ text: String) {
                draft.flow.steps.append(StudioStep(kind: .instruction, text: text))
            }
            switch self {
            case .fix, .feature:
                next(
                    self == .fix
                        ? "Fix the root cause and add a regression test."
                        : "Implement the planned feature and tests.")
                draft.flow.steps.append(
                    StudioStep(
                        kind: .parallel, text: "Review the changes for regressions.",
                        alternate: "Run the relevant tests and report failures."))
                next("Summarize both results and flag any unresolved issues. Do not publish.")
            case .review:
                next("Check the proposed changes for risks and missing tests.")
                next("Summarize findings with file references. Do not post.")
            case .research:
                next("Cross-check the evidence against independent sources.")
                next("Answer the question with citations and uncertainties.")
            case .report:
                next("Draft the report using the gathered sources.")
                next("Edit for clarity and verify each claim.")
            case .compare:
                next("Compare the options against the criteria.")
                next("Recommend one option and explain the trade-offs.")
            case .meeting:
                next("Prepare an agenda with decisions and open questions.")
                next("Write a short meeting brief.")
            case .briefing:
                next("Prioritize anything requiring action.")
                next("Write a concise briefing with source links.")
            case .document:
                next("Extract findings with page references.")
                next("Recommend next steps and identify uncertainties.")
            }
            return draft
        }
    }

    /// No task in the run can change without someone reopening it.
    static func isFinished(_ states: [String?]) -> Bool {
        states.allSatisfy { ["done", "archived", "cancelled"].contains($0) }
    }

    static func progress(_ states: [String?]) -> String {
        if states.contains("failed") { return "Failed" }
        if states.contains("blocked") { return "Blocked" }
        if states.contains("review") { return "In review" }
        if states.contains("running") { return "Running" }
        guard !states.isEmpty else { return "Status unavailable" }
        if states.allSatisfy({ $0 == "done" }) { return "Completed" }
        if states.allSatisfy({ ["done", "ready", "todo", "scheduled"].contains($0) }) {
            return "Waiting"
        }
        return "Status unavailable"
    }

    struct Stage: Equatable {
        let text: String
        let agent: String
        let parents: [Int]
    }

    enum Invalid: String, LocalizedError {
        case incomplete = "Enter a name, objective and instructions for every branch."
        case missing = "Select an available agent for each stage."
        case unsupported = "Draft only. Hermes Kanban cannot resume an approval or route conditional outcomes here."
        var errorDescription: String? { rawValue }
    }

    func plan(agents: Set<String>) throws -> [Stage] {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.incomplete }
        var stages = [Stage]()
        var dependencies = [Int]()
        func append(_ text: String, _ override: String) throws {
            let owner = override.isEmpty ? agent : override
            let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.isEmpty else { throw Invalid.incomplete }
            guard !owner.isEmpty, agents.contains(owner) else { throw Invalid.missing }
            stages.append(Stage(text: request, agent: owner, parents: dependencies))
        }
        try append(objective, agent)
        dependencies = [0]
        for step in flow.steps {
            let start = stages.count
            switch step.kind {
            case .approval, .condition: throw Invalid.unsupported
            case .instruction: try append(step.text, step.assignee)
            case .parallel:
                try append(step.text, step.assignee)
                try append(step.alternate, step.alternateAssignee)
            }
            dependencies = Array(start..<stages.count)
        }
        return stages
    }

    struct Readback: Decodable {
        struct Card: Decodable {
            let id: String
            let status: String
            let assignee: String?
            enum CodingKeys: String, CodingKey {
                case id, status, assignee, body
                case projectID = "project_id"
            }
            let projectID: String?
            let body: String?
        }
        let task: Card
        let parents: [String]
        func matches(id: String, owner: String, project: String?, body: String, dependencies: [String]) -> Bool {
            task.id == id && task.assignee == owner && task.projectID == project && task.body == body
                && Set(parents) == Set(dependencies) && task.status == (dependencies.isEmpty ? "blocked" : "todo")
        }
    }
}

extension FactoryWorkflow {
    /// A template opened but not changed. The project comes from the library, not an edit.
    var isUntouchedStarter: Bool {
        guard let starter = Starter(rawValue: name), objective.isEmpty, agent.isEmpty, sourceRequest == nil else {
            return false
        }
        func content(_ steps: [StudioStep]) -> [[String]] {
            steps.map { [$0.kind.rawValue, $0.text, $0.alternate, $0.assignee, $0.alternateAssignee] }
        }
        return content(flow.steps) == content(starter.make().flow.steps)
    }
}

extension TaskComposerDestination {
    @MainActor func launchFactory(
        _ draft: FactoryWorkflow, stages: [FactoryWorkflow.Stage], key: UUID,
        record: (String) -> Void, releasing: () -> Void
    ) async -> String? {
        guard isCurrent, let cli = control.cli, !stages.isEmpty, control.canMutateKanbanTask(.unblock) else {
            return nil
        }
        defer {
            if isCurrent {
                control.refreshGlobalKanban()
                control.refreshKanban()
            }
        }
        var ids = [String]()
        func read(_ id: String) async -> FactoryWorkflow.Readback? {
            guard isCurrent, let response = try? await cli.kanbanShow(boardSlug: "default", taskID: id),
                response.succeeded, isCurrent
            else { return nil }
            return try? JSONDecoder().decode(FactoryWorkflow.Readback.self, from: Data(response.stdout.utf8))
        }
        for (index, stage) in stages.enumerated() {
            guard isCurrent, !Task.isCancelled else { return nil }
            let parents = stage.parents.map { ids[$0] }
            let parent = parents.first.map { KanbanTaskIdentity(boardSlug: "default", taskID: $0) }
            let body = index == 0 ? stage.text : "Workflow: \(draft.name)\n\nStage: \(stage.text)"
            let result = await control.createProjectTask(
                title: index == 0 ? draft.name : "\(draft.name) · \(index + 1): \(stage.text.prefix(70))",
                body: body, projectID: draft.project, parent: parent, assignee: stage.agent,
                additionalParentIDs: Array(parents.dropFirst()), hold: index == 0,
                idempotencyKey: "factory:\(key):\(index)", expectedBinding: binding, expectedProfile: profile)
            guard isCurrent, case .confirmed(let receipt) = result, receipt.board == "default",
                !ids.contains(receipt.id)
            else { return nil }
            record(receipt.id)
            guard let row = await read(receipt.id),
                row.matches(
                    id: receipt.id, owner: stage.agent,
                    project: draft.project, body: body, dependencies: parents)
            else { return nil }
            ids.append(receipt.id)
        }
        // Never retry a release: the task may already have run and blocked again.
        guard let root = ids.first, let check = await read(root),
            check.matches(
                id: root, owner: draft.agent,
                project: draft.project, body: stages[0].text, dependencies: []), isCurrent, !Task.isCancelled,
            control.canMutateKanbanTask(.unblock)
        else { return nil }
        releasing()
        _ = try? await cli.kanbanUnblock(boardSlug: "default", taskID: root, reason: "Factory dependencies verified")
        guard let result = await read(root), result.task.id == root,
            ["ready", "running", "review", "done"].contains(result.task.status)
        else { return nil }
        return root
    }
}
