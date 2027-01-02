import SwiftUI

struct ChatWorkflowInspector: View {
    let model: DockModel
    let control: ControlCenterModel
    let botMode: BotModeModel
    let openBoard: (KanbanTaskSummary?) -> Void
    @State private var revision = 0

    var body: some View {
        let scope = ChatWorkflows.scope(model, control)
        FactoryWorkspace(
            control: control, bots: botMode.visibleBots, avatarImages: botMode.avatarImages,
            gateway: model.gatewaySettings.name, storage: ChatWorkflows.storage(model, control),
            session: { id in model.sessions.first { $0.id == id } }, open: { openBoard($0) },
            navigate: { _ in openBoard(nil) }, revision: revision, state: model.composer.workflows, scope: scope
        )
        .id("\(scope).\(control.clientBindingGeneration)")
        .onReceive(control.$globalKanbanTasks.dropFirst()) { _ in revision &+= 1 }
        .onReceive(control.$globalKanbanIsCurrent.dropFirst()) { _ in revision &+= 1 }
        .onReceive(control.workspacePresentationChanges) { revision &+= 1 }
        .onReceive(control.$kanbanTaskInspections.dropFirst()) { _ in revision &+= 1 }
        .task {
            control.bind(to: model)
            control.refreshTaskCreationCapabilities()
            control.refreshSidebarCapabilities()
            control.refreshGlobalKanban()
            await botMode.refreshNow(force: true)
        }
    }
}

struct FactoryWorkspace: View {
    let control: ControlCenterModel
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    private var choices: [BotChatChoice] {
        BotChatChoice.newChatChoices(bots: bots, avatars: avatarImages, gatewayID: nil)
    }
    @ViewBuilder private func agentLabel(_ id: String?) -> some View {
        if let choice = choices.first(where: { $0.bot.id == id }) {
            BotChatChoiceLabel(choice: choice)
        } else {
            Text(id == nil ? "Unassigned" : "Unavailable")
        }
    }
    let gateway: String
    let storage: String
    var session: (String) -> HermesSession? = { _ in nil }
    @Environment(\.openKanbanChat) private var openChat
    let open: (KanbanTaskSummary) -> Void
    let navigate: (ControlTab) -> Void
    var revision = 0
    @ObservedObject var state: ChatWorkflows
    let scope: String
    @State private var building = false
    @State private var drafts = [FactoryWorkflow]()
    @State private var discard: FactoryWorkflow?
    @FocusState private var editingStep: Int?
    @State private var removedFrom: FactoryWorkflow?
    @State private var afterRemoval: FactoryWorkflow?
    @State private var quick = false
    @State private var focusedRun: UUID?
    @State private var goalProject: String?
    @State private var descriptionText = ""
    @State private var expandedSections = Set<String>()
    @State private var loaded = false
    @State private var draftReadError = false
    @State private var run: Submission?
    @State private var selected: KanbanTaskIdentity?
    @State private var project: String?
    @State private var owner: String?
    @State private var filter = "All"
    @State private var graph = true
    @State private var draft = FactoryWorkflow()
    @State private var draftSave: Task<Void, Never>?
    @State private var templates = [FactoryWorkflow]()
    @State private var reviewing = false
    @State private var busy = false
    @State private var message = ""
    @State private var pending: Submission?
    struct Submission: Codable, Sendable {
        let key: UUID
        let draft: FactoryWorkflow
        var ids = [String]()
        var started: Date?
        var releasing = false
    }
    private var projects: [TaskProjectEntry] {
        TaskWorkspacePresentation.make(
            tasks: control.globalKanbanTasks, projects: control.projects, scope: .all
        )
        .projects
    }
    private var agents: Set<String> { Set(bots.map(\.id)) }
    private var blocker: String? {
        if quick {
            let instructions = [draft.objective] + draft.flow.steps.map(\.text)
            if let i = instructions.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return "Fill in step \(i + 1)."
            }
            if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name this plan." }
        }
        do { _ = try draft.plan(agents: agents) } catch { return error.localizedDescription }
        if let id = draft.project, !projects.contains(where: { $0.id == id }) {
            return "Select an available project."
        }
        if let reason = control.taskCreationBlocker(
            needsBody: true, projectID: draft.project, assigned: true)
        {
            return reason
        }
        guard control.canMutateKanbanTask(.unblock), control.capabilityAvailable("kanban.create.park"),
            draft.flow.steps.isEmpty || control.capabilityAvailable("kanban.create.parent")
        else {
            return "Draft only. This gateway hasn’t verified staging, dependencies and release."
        }
        return nil
    }
    @State private var query = ""
    @State private var wide = false
    @Environment(\.dockWorkspaceScale) private var scale

    @State private var runs: [Submission] = []
    private var agentFilter: some View {
        FactoryAgentPicker(
            label: "Agent", empty: "All agents", choices: choices,
            selection: Binding(
                get: { owner ?? "" }, set: { owner = $0.isEmpty ? nil : $0 }))
    }
    private func matchesAgent(_ workflow: FactoryWorkflow) -> Bool {
        guard let owner else { return true }
        return workflow.agent == owner
            || workflow.flow.steps.contains {
                $0.assignee == owner || ($0.kind == .parallel && $0.alternateAssignee == owner)
            }
    }
    private var library: some View {
        var tasks = [String: KanbanTaskSummary]()
        if control.globalKanbanIsCurrent {
            for task in control.globalKanbanTasks where task.boardSlug == "default" {
                tasks[task.id] = task
            }
        }
        let saved = templates.reversed().filter(matchesAgent)
        let recent = runs.filter { matchesAgent($0.draft) }
        let unfinished = drafts.filter(matchesAgent)
        let siblings = Dictionary(grouping: drafts.reversed(), by: \.name)
        let first = !recent.isEmpty ? "Recent work" : !unfinished.isEmpty ? "Drafts" : "Saved"
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if let pending {
                    Button("Check unconfirmed launch") {
                        draft = pending.draft
                        building = true
                    }.buttonStyle(.dockSecondary)
                }
                if let item = runs.first(where: { $0.key == focusedRun }) {
                    runDetails(item, tasks: tasks)
                } else {
                    if pending == nil { starters }
                    librarySection("Recent work", recent.map(\.key), first: first) { key in
                        if let item = recent.first(where: { $0.key == key }) {
                            let states = item.ids.map { tasks[$0]?.status }
                            Button {
                                focusedRun = item.key
                            } label: {
                                workflowRow(
                                    item.draft.name, detail: runSummary(item, states), workflow: item.draft,
                                    states: states, opens: true)
                            }.buttonStyle(.dockHover).help("Show progress")
                        }
                    }
                    librarySection("Drafts", unfinished.map(\.id), first: first) { id in
                        if let item = unfinished.first(where: { $0.id == id }) {
                            draftRow(item, siblings: siblings[item.name] ?? [])
                        }
                    }
                    librarySection("Saved", saved.map(\.id), first: first) { id in
                        if let item = saved.first(where: { $0.id == id }) {
                            Button {
                                edit(item)
                            } label: {
                                workflowRow(
                                    item.name, suffix: version(item) > 1 ? "v\(version(item))" : nil,
                                    detail: Text(item.objective.isEmpty ? "Ready for a new goal" : item.objective),
                                    workflow: item, opens: true)
                            }.buttonStyle(.dockHover).disabled(pending != nil).help("Open saved workflow")
                        }
                    }
                    if saved.isEmpty && recent.isEmpty && unfinished.isEmpty && owner != nil {
                        HStack {
                            Text("No work for this agent.").foregroundStyle(Color.dockSecondaryText)
                            Spacer(minLength: 0)
                            agentFilter.dockPadding(.trailing, -DockSpacing.control)
                        }
                    }
                }
            }.dockPadding(.vertical, 12).dockPadding(.horizontal, DockSpacing.control)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.dockEdgeAligned()
    }

    /// The first visible section carries the filter, so the list needs no heading of its own.
    @ViewBuilder private func librarySection<Row: View>(
        _ title: String, _ ids: [UUID], first: String, @ViewBuilder row: @escaping (UUID) -> Row
    ) -> some View {
        if !ids.isEmpty {
            // A lone extra row costs no more than the button that would hide it.
            let limit = ids.count == 5 ? 5 : 4
            let all = expandedSections.contains(title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).dockFont(.body, weight: .semibold)
                    Text("\(ids.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    Spacer(minLength: 0)
                    if title == first {
                        if !choices.isEmpty || owner != nil {
                            agentFilter.dockPadding(.trailing, runs.isEmpty ? -DockSpacing.control : 0)
                        }
                        if !runs.isEmpty {
                            DockIconButton(icon: .arrowsClockwise, label: "Refresh workflow status") {
                                control.refreshGlobalKanban()
                            }
                        }
                    }
                }.frame(minHeight: 28)
                ForEach(all ? ids : Array(ids.prefix(limit)), id: \.self) { row($0).dockEdgeAligned() }
                if ids.count > limit {
                    Button(all ? "Show fewer" : "Show all \(ids.count)") {
                        if all { expandedSections.remove(title) } else { expandedSections.insert(title) }
                    }.buttonStyle(.dockLink).dockPadding(.top, 6)
                }
            }
        }
    }

    private func workflowRow(
        _ title: String, suffix: String? = nil, detail: Text, workflow: FactoryWorkflow, states: [String?] = [],
        opens: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(title).dockFont(.body, weight: .medium).lineLimit(1)
                    if let suffix {
                        Text(suffix).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).fixedSize()
                    }
                }
                detail.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            FactoryTrail(workflow: workflow, choices: choices, states: states).fixedSize()
            if opens { DockIcon(.caretRight, size: 12, color: Color.dockSecondaryText).frame(width: 28) }
        }
        .frame(minHeight: 40)
        .dockPadding(.leading, DockSpacing.control).dockPadding(.trailing, opens ? 0 : DockSpacing.control)
        .dockPadding(.vertical, 6).contentShape(Rectangle())
    }

    private func draftRow(_ item: FactoryWorkflow, siblings: [FactoryWorkflow]) -> some View {
        let goal = item.objective.isEmpty ? item.sourceRequest ?? "" : item.objective
        let place = item.project.map { id in projects.first { $0.id == id }?.name ?? "Unavailable project" }
        let number = siblings.count > 1 ? siblings.firstIndex { $0.id == item.id } : nil
        return HStack(spacing: 0) {
            Button {
                edit(item)
            } label: {
                workflowRow(
                    item.name.isEmpty ? "Untitled workflow" : item.name, suffix: number.map { "(\($0 + 1))" },
                    detail: Text(
                        [place, goal.isEmpty ? "No goal yet" : goal].compactMap { $0 }.joined(separator: ": ")),
                    workflow: item)
            }.buttonStyle(.dockHover).disabled(pending != nil).help("Continue editing")
            DockMenu {
                Button("Discard draft…", role: .destructive) { discard = item }
            } label: {
                DockIcon(.dotsThree, size: 18).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel("Draft actions").disabled(pending != nil || draftReadError)
        }
    }

    private func runSummary(_ item: Submission, _ states: [String?]) -> Text {
        let progress = FactoryWorkflow.progress(states)
        let done = states.filter { $0 == "done" }.count
        var rest = states.contains(nil) || done == states.count ? "" : ", \(done) of \(states.count) done"
        if let date = item.started { rest += ", started \(date.formatted(.relative(presentation: .named)))" }
        let urgent = progress == "Failed" || progress == "Blocked"
        return Text(
            "\(Text(progress).foregroundStyle(urgent ? Color.dockWarning : Color.dockSecondaryText))\(rest)")
    }

    private func runDetails(_ item: Submission, tasks: [String: KanbanTaskSummary]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    focusedRun = nil
                } label: {
                    DockIconLabel("Workflows", icon: .arrowLeft)
                }.buttonStyle(.dockLink)
                Spacer()
                DockIconButton(icon: .arrowsClockwise, label: "Refresh progress") {
                    control.refreshGlobalKanban()
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.draft.name).dockFont(.body, weight: .semibold)
                runSummary(item, item.ids.map { tasks[$0]?.status }).dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            if let stages = try? item.draft.plan(
                agents: agents.union(
                    [item.draft.agent]
                        + item.draft.flow.steps.flatMap { [$0.assignee, $0.alternateAssignee] }))
            {
                ForEach(stages.indices, id: \.self) { i in
                    let stage = stages[i]
                    VStack(alignment: .leading, spacing: 4) {
                        let current = item.ids.indices.contains(i) ? tasks[item.ids[i]] : nil
                        stepLine(i + 1) {
                            Text(stage.text).textSelection(.enabled).frame(
                                maxWidth: .infinity, alignment: .leading)
                        } detail: {
                            HStack {
                                agentLabel(current?.assignee ?? stage.agent)
                                if let current {
                                    KanbanTenantPill(tenant: current.tenant)
                                    Button {
                                        open(current)
                                    } label: {
                                        status(current).dockHoverInset()
                                    }.buttonStyle(.dockHover).help("Open in Kanban")
                                } else {
                                    Text("Status unavailable").dockFont(.metadata)
                                }
                            }
                        }

                        if item.ids.indices.contains(i), let task = tasks[item.ids[i]] {
                            if let id = task.sessionID, let conversation = session(id), let openChat {
                                Button("Open chat") { openChat(conversation) }.buttonStyle(.dockLink)
                            }
                            if task.status == "todo" {
                                let waiting = stage.parents.filter {
                                    item.ids.indices.contains($0)
                                        && tasks[item.ids[$0]]?.status != "done"
                                }
                                if !waiting.isEmpty {
                                    Text(
                                        "Waiting for step "
                                            + waiting.map { String($0 + 1) }.joined(separator: ", ")
                                    ).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                }
                            } else if let note = task.latestEventNote {
                                Text(note).lineLimit(2).dockFont(.metadata).foregroundStyle(
                                    Color.dockSecondaryText)
                            }
                        }
                    }.dockPadding(.vertical, 5)
                }
            }
            DockChipFlow(spacing: 14) {
                Button("Save for reuse") { save(item.draft) }.buttonStyle(.dockLink).disabled(
                    pending != nil
                        || templates.contains {
                            $0.name == item.draft.name && $0.flow == item.draft.flow
                                && $0.objective == item.draft.objective && $0.agent == item.draft.agent
                                && $0.project == item.draft.project
                        })
                Button("Run again") {
                    var copy = item.draft
                    copy.id = UUID()
                    focusedRun = nil
                    edit(copy)
                    reviewing = !quick
                }.buttonStyle(.dockLink).disabled(pending != nil)
                Button("View dependencies") {
                    run = item
                    selected = item.ids.first.map {
                        KanbanTaskIdentity(boardSlug: "default", taskID: $0)
                    }
                    query = ""
                    project = nil
                    filter = "All"
                    owner = nil
                    graph = true
                }.buttonStyle(.dockLink)
            }.frame(maxWidth: .infinity, alignment: .leading).dockPadding(.vertical, 8)
        }
    }
    private func edit(_ value: FactoryWorkflow) {
        guard pending == nil else { return }
        if building && draft.id != value.id { storeDraft(draft) }
        draft = value
        message = ""
        reviewing = false
        quick =
            !value.objective.isEmpty && !value.needsManualPlan
            && value.flow.steps.allSatisfy { $0.kind == .instruction }
        building = true
    }
    private func storeDraft(_ value: FactoryWorkflow, remove: Bool = false) {
        if value.id == draft.id {
            draftSave?.cancel()
            draftSave = nil
        }
        guard loaded, !draftReadError, pending == nil else { return }
        if templates.contains(value) { return }
        // Looking at a template isn't work worth keeping.
        if value.isUntouchedStarter && !drafts.contains(where: { $0.id == value.id }) { return }
        let empty =
            value.sourceRequest == nil && value.name.isEmpty && value.objective.isEmpty && value.flow.steps.isEmpty
            && value.agent.isEmpty && value.project == nil
        do {
            drafts = try FactoryWorkflow.updateDraft(value, storage: storage, remove: remove || empty)
        } catch { message = "Couldn’t update local drafts. Save a version before leaving." }
    }
    private var starters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New workflow").dockFont(.body, weight: .semibold)
            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    "Describe your goal", text: $descriptionText,
                    prompt: Text("Describe the work, such as “Review the changes, then run the tests”")
                        .foregroundStyle(Color.dockSecondaryText),
                    axis: .vertical
                )
                .textFieldStyle(.plain).labelsHidden().lineLimit(3...7).accessibilityLabel("Describe your goal")
                HStack(spacing: 6) {
                    projectPicker($goalProject, empty: "Scratch")
                    Spacer(minLength: 0)
                    Button("Preview plan") {
                        guard var value = FactoryWorkflow.described(descriptionText) else { return }
                        value.project = goalProject
                        var roles = [String: String]()
                        for bot in bots {
                            roles[bot.id] = [bot.title, bot.description].compactMap { $0 }.joined(separator: " ")
                        }
                        value.suggestOwners(
                            roles,
                            fallback: bots.first(where: \.isDefault)?.id ?? (bots.count == 1 ? bots[0].id : ""))
                        edit(value)
                        descriptionText = ""
                    }.buttonStyle(.dockPrimary).fixedSize().keyboardShortcut(.return, modifiers: .command).disabled(
                        descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || descriptionText.utf8.count > 6000)
                }
            }.dockPadding(12).dockWell(radius: 12)
            if descriptionText.utf8.count > 6000 {
                Text("Shorten your request to fit the 6 KB limit.").foregroundStyle(Color.dockWarning)
            }
            DockChipFlow(spacing: 6) {
                ForEach([FactoryWorkflow.Starter.feature, .fix, .review], id: \.self) { starter in
                    Button {
                        openStarter(starter)
                    } label: {
                        DockIconLabel(starter.rawValue, icon: templateIcon(starter))
                    }.buttonStyle(.dockSecondary)
                }
                DockMenu(outlined: true) {
                    ForEach(
                        FactoryWorkflow.Starter.allCases.filter { ![.feature, .fix, .review].contains($0) }, id: \.self
                    ) { starter in
                        Button {
                            openStarter(starter)
                        } label: {
                            DockIconLabel(starter.rawValue, icon: templateIcon(starter))
                        }
                    }
                } label: {
                    DockMenuLabel("More templates")
                }
                Button {
                    var value = FactoryWorkflow(project: goalProject)
                    value.objective = descriptionText
                    edit(value)
                    quick = false
                } label: {
                    DockIconLabel("Blank", icon: .plus)
                }.buttonStyle(.dockSecondary).help("Build a workflow step by step")
            }
            if drafts.isEmpty && templates.isEmpty && runs.isEmpty { featuredTemplate.dockPadding(.top, 12) }
        }
    }

    private func openStarter(_ starter: FactoryWorkflow.Starter) {
        let value = starter.make()
        openExample(value)
    }

    private var featuredTemplate: some View {
        let example = FactoryWorkflow.Starter.feature.make()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(example.name).dockFont(.body, weight: .medium)
                Spacer(minLength: 4)
                Button("Use template") { openExample(example) }.buttonStyle(.dockSecondary)
            }
            FactoryRoute(workflow: example) { openExample(example) }
        }
    }

    private func templateIcon(_ starter: FactoryWorkflow.Starter) -> Ph {
        switch starter {
        case .feature: .blueprint
        case .fix: .bug
        case .review: .gitPullRequest
        case .research: .binoculars
        case .report: .article
        case .compare: .scales
        case .meeting: .calendar
        case .briefing: .sun
        case .document: .fileText
        }
    }

    private func openExample(_ example: FactoryWorkflow) {
        var value = example
        value.project = goalProject
        value.objective = descriptionText
        edit(value)
        quick = false
    }

    private func stepLine<Content: View, Detail: View>(
        _ number: Int, @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number).").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                content()
                if wide { detail() }
            }
            if !wide { detail() }
        }
    }

    private func planRow(_ number: Int, _ instruction: Binding<String>, _ ownerID: Binding<String>) -> some View {
        let index = number - 1
        let effective = Binding<String>(
            get: {
                index > 0 && ownerID.wrappedValue.isEmpty ? draft.agent : ownerID.wrappedValue
            }, set: { ownerID.wrappedValue = $0 })
        return stepLine(number) {
            TextField(
                "Describe this step", text: instruction,
                prompt: Text("Describe this step").foregroundStyle(Color.dockSecondaryText), axis: .vertical
            )
            .lineLimit(1...8).accessibilityLabel("Step \(number)")
            .focused($editingStep, equals: number)
        } detail: {
            HStack(spacing: 8) {
                FactoryAgentPicker(
                    label: "", empty: index == 0 ? "Choose agent" : "Use first agent", choices: choices,
                    selection: effective
                )
                .dockPadding(.leading, wide ? 0 : -DockSpacing.control)
                DockMenu {
                    Button("Move up") { draft.changeStep(index, to: index - 1) }.disabled(index == 0)
                    Button("Move down") { draft.changeStep(index, to: index + 1) }.disabled(
                        index == draft.flow.steps.count)
                    Divider()
                    Button("Remove step", role: .destructive) {
                        removedFrom = draft
                        draft.changeStep(index, to: nil)
                        afterRemoval = draft
                    }.disabled(draft.flow.steps.isEmpty)
                } label: {
                    DockIcon(.dotsThree, size: 18).frame(width: 28, height: 28).contentShape(Rectangle())
                }.fixedSize().accessibilityLabel(
                    "Step \(number) options")
            }
        }.dockPadding(.vertical, 4)
    }

    private var quickPlan: some View {
        VStack(alignment: .leading, spacing: 10) {
            if draft.sourceRequest == nil || draft.name.isEmpty {
                TextField(
                    "Plan name", text: $draft.name, prompt: Text("Plan name").foregroundStyle(Color.dockSecondaryText)
                )
                .accessibilityLabel(
                    "Plan name")
            }
            DockChipFlow(spacing: 10) {
                projectPicker($draft.project, empty: "Scratch workspace").frame(maxWidth: 260)
                Text(gateway).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .help("Profile: \(control.projectProfileID ?? "default") · default board")
            }
            Divider()
            planRow(1, $draft.objective, $draft.agent)
                .onChange(of: draft.objective) { previous, next in
                    if draft.sourceRequest != nil && draft.name == String(previous.prefix(64)) {
                        draft.name = String(next.prefix(64))
                    }
                }
            ForEach($draft.flow.steps) { $step in
                Divider()
                let index = draft.flow.steps.firstIndex { $0.id == step.id } ?? 0
                planRow(index + 2, $step.text, $step.assignee)
            }
            Divider()
            HStack {
                Button {
                    draft.flow.steps.append(StudioStep(kind: .instruction))
                    editingStep = draft.flow.steps.count + 1
                } label: {
                    DockIconLabel("Add step", icon: .plus)
                }.buttonStyle(.dockLink)
                if draft == afterRemoval, let removedFrom {
                    Button("Undo removal") {
                        draft = removedFrom
                        afterRemoval = nil
                    }.buttonStyle(.dockLink)
                }
            }
            DockChipFlow(spacing: 12) {
                Button("Start work") { launch() }.buttonStyle(.dockPrimary).disabled(blocker != nil)
                useInChat
                Button("Advanced") { quick = false }.buttonStyle(.dockLink)
                Button("Save") { save() }.buttonStyle(.dockLink).disabled(
                    draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || templates.contains(draft))
            }
        }
    }
    private var backButton: some View {
        Button {
            if building { storeDraft(draft) }
            owner = nil
            building = false
            quick = false
            reviewing = false
            run = nil
            message = ""
        } label: {
            DockIcon(.arrowLeft, size: 17).frame(width: 28, height: 28).contentShape(Rectangle())
        }.buttonStyle(.dockHover).accessibilityLabel("Workflows").help("Back to workflows")
    }

    private var toolbar: some View {
        DockChipFlow(spacing: 10) {
            if building || run != nil {
                backButton
                if let run {
                    Text(run.draft.name).fontWeight(.semibold)
                } else if building {
                    Text(
                        quick ? "Plan" : "Review workflow"
                    )
                    .fontWeight(.semibold)
                }
            }
            if !runs.isEmpty && !building {
                DockIconButton(icon: .arrowsClockwise, label: "Refresh workflow status") {
                    control.refreshGlobalKanban()
                    if let task = control.globalKanbanTasks.first(where: { $0.taskIdentity == selected }) {
                        control.inspectKanbanTask(task)
                    }
                }
            }
        }
    }
    private func receive(_ choice: ChatWorkflows.Choice?) {
        guard loaded, let choice, choice.scope == scope else { return }
        guard pending == nil, !busy else {
            message = "Resolve the existing launch before opening another workflow."
            return
        }
        state.request = nil
        run = nil
        edit(choice.draft)
        quick = false
    }

    private func revealRun() {
        guard loaded, let item = state.reveal else { return }
        guard pending == nil, !busy else {
            message = "Resolve the existing launch before opening another workflow."
            return
        }
        state.reveal = nil
        if building { storeDraft(draft) }
        building = false
        reviewing = false
        run = item
        selected = item.ids.first.map { KanbanTaskIdentity(boardSlug: "default", taskID: $0) }
        query = ""
        project = nil
        owner = nil
        filter = "All"
        graph = true
    }

    private var useInChat: some View {
        Button("Use in chat") {
            state.selection = .init(scope: scope, draft: draft)
            message = "Selected for your next message."
        }.buttonStyle(.dockSecondary)
            .disabled(pending != nil || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if building || run != nil {
                VStack(spacing: 0) {
                    Group {
                        if building && !quick && !reviewing {
                            HStack(spacing: 8) {
                                backButton
                                TextField(
                                    "Name your workflow", text: $draft.name,
                                    prompt: Text("Name your workflow").foregroundStyle(Color.dockSecondaryText)
                                ).accessibilityLabel("Workflow name").disabled(pending != nil)
                                if !draft.name.isEmpty || !draft.objective.isEmpty || !draft.flow.steps.isEmpty {
                                    DockIconButton(icon: .copy, label: "Duplicate workflow") {
                                        storeDraft(draft)
                                        draft.id = UUID()
                                        draft.name += " copy"
                                    }.disabled(pending != nil)
                                }
                            }
                        } else {
                            toolbar
                        }
                    }
                    .dockPadding(.top, 9)
                    .dockPadding(.bottom, 11)
                    Divider()
                }
            }
            if busy { DockLoadingState(title: "Verifying workflow…") }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            if draftReadError { Text("Drafts couldn't be read. Save a version to keep edits.") }
            if building {
                ScrollView {
                    builder.dockPadding(.vertical, 4).dockPadding(.horizontal, DockSpacing.control)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.dockEdgeAligned()
                if !quick && !reviewing {
                    Divider()
                    workflowActions
                }
            } else if run != nil {
                overview
            } else {
                library
            }
        }
        // Unstyled text would otherwise use the larger system default.
        .dockFont(.body)
        .textFieldStyle(DockGlassTextFieldStyle(compact: true))
        .frame(maxWidth: run == nil ? 840 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
        .dockPadding(.bottom, 10)
        .disabled(busy)
        .onGeometryChange(for: Bool.self) { [scale] in
            $0.size.width >= 850 * scale
        } action: {
            wide = $0
        }
        .dockConfirmation(
            "Discard this draft? Saved versions and runs won’t change.",
            isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard
        ) { value in
            Button("Discard draft", role: .destructive) { storeDraft(value, remove: true) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: draft) { previous, next in
            draftSave?.cancel()
            guard building, pending == nil else { return }
            if templates.contains(previous) && next.id == previous.id && previous != next {
                draft.id = UUID()
            } else {
                draftSave = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    guard !Task.isCancelled, building, draft == next else { return }
                    storeDraft(next)
                }
            }
        }
        .onChange(of: pending == nil && !busy) { _, idle in
            guard idle else { return }
            receive(state.request)
            revealRun()
        }
        .onChange(of: state.reveal?.key) { _, _ in revealRun() }
        .onChange(of: state.request?.draft.id) { _, _ in receive(state.request) }
        .onDisappear { if building { storeDraft(draft) } }
        .task(id: storage) {
            let prefix = storage + ".run."
            let initial = Set(runs.map(\.key))
            let history = await Task.detached(priority: .utility) {
                UserDefaults.standard.dictionaryRepresentation().compactMap {
                    key, value -> Submission? in
                    guard key.hasPrefix(prefix), let data = value as? Data,
                        let item = try? JSONDecoder().decode(Submission.self, from: data),
                        let root = item.ids.first, key == prefix + root
                    else { return nil }
                    return item
                }.sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
            }.value
            guard !Task.isCancelled else { return }
            let added = runs.filter { !initial.contains($0.key) }
            let keys = Set(added.map(\.key))
            runs = added + history.filter { !keys.contains($0.key) }
        }
        .onAppear {
            if let data = UserDefaults.standard.data(forKey: storage + ".drafts") {
                do { drafts = try JSONDecoder().decode([FactoryWorkflow].self, from: data) } catch {
                    draftReadError = true
                }
            }
            loaded = true
            if let data = UserDefaults.standard.data(forKey: storage + ".templates") {
                do { templates = try JSONDecoder().decode([FactoryWorkflow].self, from: data) } catch {
                    message = "Couldn’t load saved workflows."
                }
            }
            if let data = UserDefaults.standard.data(forKey: storage + ".pending"),
                let saved = try? JSONDecoder().decode(Submission.self, from: data)
            {
                pending = saved
                draft = saved.draft
                building = true
            }
            receive(state.request)
            revealRun()
        }
    }

    private func projectPicker(_ value: Binding<String?>, empty: String) -> some View {
        let selected = projects.first { $0.id == value.wrappedValue }
        return DockMenu(outlined: false) {
            projectChoices(value, empty: empty)
        } label: {
            HStack(spacing: 5) {
                DockIcon(.folder, size: 15)
                Text(selected?.name ?? (value.wrappedValue == nil ? empty : "Unavailable")).lineLimit(1)
                DockIcon(.caretDown, size: 12)
            }.dockHoverInset()
        }.help("Project").dockPadding(.leading, -DockSpacing.control)
    }
    private func projectChoices(_ value: Binding<String?>, empty: String) -> some View {
        DockMenuChoices(selection: value) {
            DockMenuOption(empty, value: String?.none)
            ForEach(projects) { DockMenuOption($0.name, value: Optional($0.id)) }
        }
    }
    private func group(_ task: KanbanTaskSummary) -> String {
        switch task.status {
        case "blocked", "review", "failed", "triage": "Needs attention"
        case "todo", "ready", "scheduled": "Queued"
        case "done", "archived", "cancelled": "Finished"
        default: "Active"
        }
    }
    private var filterCount: Int {
        [project != nil, filter != "All"].filter { $0 }.count
    }
    private var filters: some View {
        DockMenu {
            DockMenuSection("Project") { projectChoices($project, empty: "All projects") }
            DockMenuSection("Status") {
                DockMenuChoices(selection: $filter) {
                    ForEach(["All", "Needs attention", "Active", "Queued", "Finished"], id: \.self) {
                        DockMenuOption($0, value: $0)
                    }
                }
            }
            Divider()
            Button("Clear filters") {
                project = nil
                filter = "All"
            }.disabled(filterCount == 0)
        } label: {
            DockIconLabel(filterCount == 0 ? "Filter" : "Filter (\(filterCount))", icon: .funnel).dockHoverInset()
        }.fixedSize()
    }
    private func status(_ task: KanbanTaskSummary) -> some View {
        let lane = KanbanBoardPresentation.knownLane(for: task.status)
        return HStack(spacing: 5) {
            DockStatusIcon(state: lane?.statusIconState ?? .unknown, size: 12, animates: false)
            Text(KanbanInspectorPresentation.eventStatusTitle(task.status)).dockFont(
                .metadata, weight: .medium)
        }.foregroundStyle(lane?.color ?? Color.dockSecondaryText).fixedSize()
    }
    @ViewBuilder private var overview: some View {
        let refresh = control.refreshState(for: "kanban.global")
        if refresh?.error != nil { Text("Refresh failed. Check the gateway and try again.") }
        if !control.globalKanbanIsCurrent {
            if refresh?.isRefreshing == true {
                DockLoadingState(title: "Loading work…")
            } else {
                Text("Work isn’t current. Refresh to reconnect.")
            }
        } else if control.globalKanbanTasks.isEmpty {
            Text("These steps aren’t available on this gateway.")
        } else {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let ids = Set(run?.ids ?? [])
            let rows = control.globalKanbanTasks.filter { task in
                task.boardSlug == "default" && ids.contains(task.id)
                    && (project == nil || task.projectID == project)
                    && (owner == nil || task.assignee == owner)
                    && (filter == "All" || group(task) == filter)
                    && (search.isEmpty || task.title.localizedCaseInsensitiveContains(search)
                        || task.id.localizedCaseInsensitiveContains(search)
                        || task.assignee?.localizedCaseInsensitiveContains(search) == true)
            }
            let current =
                rows.first { $0.taskIdentity == selected } ?? rows.first { group($0) == "Needs attention" }
                ?? rows.first { group($0) == "Active" } ?? rows.first
            if wide && graph, let current {
                HStack(alignment: .top, spacing: 20) {
                    queue(rows, current: current).frame(width: 340 * scale)
                    Divider()
                    ScrollView {
                        inspection(current).dockPadding(.bottom, 12).dockPadding(.horizontal, DockSpacing.control)
                    }.id(current.taskIdentity)
                        .frame(
                            maxWidth: .infinity, alignment: .leading)
                }
            } else {
                queue(rows, current: current)
            }
        }
    }
    private func queue(_ rows: [KanbanTaskSummary], current: KanbanTaskSummary?) -> some View {
        let groups = Dictionary(grouping: rows, by: group)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                DockSearchField(placeholder: "Find stage", text: $query)
                filters
                DockIconButton(
                    icon: graph ? .listChecks : .gitBranch, label: graph ? "List view" : "Graph view"
                ) {
                    graph.toggle()
                }
            }
            agentFilter.dockEdgeAligned()
            if rows.isEmpty { Text("No matching stages").foregroundStyle(Color.dockSecondaryText) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(["Needs attention", "Active", "Queued", "Finished"], id: \.self) { name in
                        if let tasks = groups[name] {
                            HStack(spacing: 6) {
                                Text(name).dockFont(.body, weight: .semibold)
                                Text("\(tasks.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }.dockPadding(.vertical, 6).accessibilityAddTraits(.isHeader)
                            ForEach(tasks, id: \.taskIdentity) { task in
                                let chosen = current?.taskIdentity == task.taskIdentity
                                Button {
                                    selected = task.taskIdentity
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(verbatim: task.title).dockFont(.body, weight: chosen ? .semibold : .medium)
                                            .foregroundStyle(Color.dockPrimaryText).multilineTextAlignment(.leading)
                                            .lineLimit(2)
                                        KanbanTenantPill(tenant: task.tenant)
                                        HStack {
                                            status(task)
                                            Spacer(minLength: 4)
                                            agentLabel(task.assignee).dockFont(.metadata).lineLimit(1)
                                                .foregroundStyle(Color.dockSecondaryText)
                                        }
                                    }.dockPadding(10).frame(maxWidth: .infinity, alignment: .leading)
                                        .background {
                                            if chosen {
                                                RoundedRectangle(cornerRadius: DockLayout.controlRadius).fill(
                                                    Color.dockAccent.opacity(0.12))
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }.buttonStyle(.dockHover).accessibilityAddTraits(chosen ? .isSelected : [])
                                if chosen && !(wide && graph) {
                                    inspection(task).dockPadding(.horizontal, 10)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    @ViewBuilder private func inspection(_ task: KanbanTaskSummary) -> some View {
        let scope = KanbanDependencyPage.Scope(control)
        let entry = control.kanbanTaskInspections[task.taskIdentity]
        VStack(alignment: .leading, spacing: 12) {
            if wide && graph {
                status(task)
                Text(verbatim: task.title).dockFont(.body, weight: .semibold).textSelection(.enabled)
                KanbanTenantPill(tenant: task.tenant)
            }
            DockChipFlow(spacing: 12) {
                if wide && graph { agentLabel(task.assignee) }
                if let board = task.boardSlug, board != "default" { Text(board) }
                if let id = entry?.detail.sessionID ?? task.sessionID, let conversation = session(id),
                    let openChat
                {
                    Button("Open chat") { openChat(conversation) }.buttonStyle(.dockLink)
                }
                AttachToChatMenu(icon: true) { ChatContext(kanbanTask: task) }
                Button("Open in Kanban") { open(task) }.buttonStyle(.dockLink)
            }.foregroundStyle(Color.dockSecondaryText).dockFont(.metadata)
            Divider()
            if task.boardSlug == "default",
                let data = UserDefaults.standard.data(forKey: storage + ".run." + task.id),
                let snapshot = try? JSONDecoder().decode(Submission.self, from: data),
                snapshot.ids.first == task.id
            {
                DisclosureGroup("Submitted workflow") {
                    Text(
                        snapshot.draft.flow.outline(
                            trigger: "Manual", prompt: snapshot.draft.objective, destination: "Kanban"
                        )
                        .split(separator: "\n").dropFirst().joined(separator: "\n")
                    )
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let error = entry?.error {
                Text(error)
                Button("Retry") { control.inspectKanbanTask(task) }.buttonStyle(.dockLink)
            } else if let entry, !entry.isLoading {
                let detail = entry.detail
                if graph && detail.parents.isEmpty && detail.children.isEmpty && detail.body == nil
                    && detail.latestSummary == nil && detail.result == nil && task.latestEventNote == nil
                    && detail.runs.isEmpty && detail.handoff == nil
                {
                    Text("No linked tasks or activity yet.").foregroundStyle(Color.dockSecondaryText)
                }
                if graph && (!detail.parents.isEmpty || !detail.children.isEmpty) {
                    KanbanDependencyMap(
                        detail: detail, scope: scope, board: [], aggregate: control.globalKanbanTasks
                    ) {
                        target in
                        guard scope == KanbanDependencyPage.Scope(control) else { return }
                        open(target.task)
                    }.id(task.taskIdentity)
                }
                if let handoff = detail.handoff, task.status == detail.status {
                    KanbanHandoffView(handoff: handoff, isRefreshing: false, openActivity: { open(task) }) {
                        EmptyView()
                    }
                } else if let note = detail.lastFailureError ?? detail.result ?? detail.latestSummary
                    ?? task
                    .latestEventNote
                    ?? detail.body
                {
                    Text(note).lineLimit(5).textSelection(.enabled)
                }
                if !detail.runs.isEmpty {
                    DisclosureGroup("Run history · \(detail.runs.count)") {
                        ForEach(detail.runs) { run in
                            agentLabel(run.profile)
                            Text(
                                [run.outcome ?? run.status, run.elapsed, run.error ?? run.summary]
                                    .compactMap { $0 }.joined(separator: " · ")
                            ).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if let path = detail.workspacePath {
                    Text(path).dockFont(.metadata).textSelection(.enabled)
                }
                if !detail.skills.isEmpty {
                    Text("Skills: " + detail.skills.joined(separator: ", ")).dockFont(.metadata)
                }
            } else {
                if let summary = task.latestEventNote ?? task.detail {
                    Text(summary).lineLimit(4).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    DockLoadingIndicator().controlSize(.small)
                    Text("Loading activity…").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .task(id: task) { control.inspectKanbanTask(task) }
    }
    private var workflowActions: some View {
        let named = !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = blocker == nil && pending?.releasing != true
        return VStack(alignment: .leading, spacing: 10) {
            if pending == nil {
                if !named || draft.objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(
                        named
                            ? "Write the first instruction to get started."
                            : "Name your workflow to save it or use it in chat."
                    )
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                } else if draft.chatPrompt != nil {
                    Text("Your current assistant will follow these steps in one message.")
                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if pending == nil {
                        Button("Save version") { save() }.buttonStyle(.dockSecondary).disabled(!named)
                    }
                    Spacer(minLength: 0)
                    launchActions(ready: ready)
                }
                DockChipFlow(spacing: 10) {
                    if pending == nil {
                        Button("Save version") { save() }.buttonStyle(.dockSecondary).disabled(!named)
                    }
                    launchActions(ready: ready)
                }
            }
        }
    }

    @ViewBuilder private func launchActions(ready: Bool) -> some View {
        if pending == nil { useInChat }
        if ready || pending != nil {
            Button(pending == nil ? "Review" : "Review safe retry") { reviewing = true }
                .buttonStyle(.dockPrimary).disabled(!ready)
        }
    }

    private var builder: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let pending {
                Text(
                    "Check Kanban before starting another run. Recorded tasks: "
                        + pending.ids.joined(separator: ", ")
                )
                .textSelection(.enabled)
                Button("Inspect board") { navigate(.kanban) }.buttonStyle(.dockSecondary)
                Button("Dismiss record without changing tasks") {
                    guard !Self.active.contains(storage) else { return }
                    persist(nil)
                    reviewing = false
                }.buttonStyle(.dockLink)
            }
            if let source = draft.sourceRequest, !quick {
                DisclosureGroup("Original request") {
                    Text(source).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                if draft.needsManualPlan && !reviewing {
                    Text(
                        "Rules and schedules need manual setup. Add only steps to run now."
                    ).foregroundStyle(Color.dockSecondaryText)
                }
            }
            if quick && pending == nil {
                quickPlan
                if let source = draft.sourceRequest {
                    DisclosureGroup("Original request") { Text(source).textSelection(.enabled) }.dockFont(.metadata)
                }
            } else if reviewing, let stages = try? draft.plan(agents: agents) {
                Text(draft.name).fontWeight(.semibold)
                Text(
                    [
                        gateway, control.projectProfileID ?? "default", "default board",
                        projects.first { $0.id == draft.project }?.path ?? "Scratch workspace",
                    ].joined(separator: " · "))
                ForEach(stages.indices, id: \.self) { i in
                    let stage = stages[i]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(i + 1).")
                            agentLabel(stage.agent)
                            Text(
                                stage.parents.isEmpty
                                    ? "Start now"
                                    : "After " + stage.parents.map { String($0 + 1) }.joined(separator: " + ")
                            ).foregroundStyle(Color.dockSecondaryText)
                        }.fontWeight(.medium)
                        Text(stage.text).textSelection(.enabled)
                    }
                }
                Text(
                    "Creates assigned tasks with each agent’s configured permissions. Work starts after Hermes verifies the dependencies."
                ).foregroundStyle(Color.dockSecondaryText)
                DockChipFlow(spacing: 8) {
                    Button("Start work") { launch() }.buttonStyle(.dockPrimary).disabled(
                        blocker != nil || pending?.releasing == true)
                    Button("Back") { reviewing = false }.buttonStyle(.dockSecondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        projectPicker($draft.project, empty: "Scratch workspace")
                        Spacer(minLength: 0)
                        if draft.name.isEmpty && draft.objective.isEmpty && draft.flow.steps.isEmpty
                            && draft.agent.isEmpty
                        {
                            DockMenu(outlined: false) {
                                ForEach(FactoryWorkflow.Starter.allCases, id: \.self) { starter in
                                    Button {
                                        var value = starter.make()
                                        value.project = draft.project
                                        edit(value)
                                        quick = false
                                    } label: {
                                        DockIconLabel(starter.rawValue, icon: templateIcon(starter))
                                    }
                                }
                            } label: {
                                DockMenuLabel("Use a template").dockHoverInset()
                            }.dockPadding(.trailing, -DockSpacing.control)
                        }
                    }
                    FactorySteps(
                        workflow: $draft, choices: choices,
                        firstPrompt: FactoryWorkflow.Starter(rawValue: draft.name)?.prompt
                            ?? "What should this agent do first?")
                }.disabled(pending != nil)
            }
            if draft.chatPrompt == nil, let blocker, quick || (!draft.name.isEmpty && !draft.objective.isEmpty) {
                Text(blocker).foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private func version(_ saved: FactoryWorkflow) -> Int {
        templates.prefix { $0.id != saved.id }.filter { $0.name == saved.name }.count + 1
    }
    private func save(_ completed: FactoryWorkflow? = nil) {
        let key = storage + ".templates"
        do {
            var latest =
                try UserDefaults.standard.data(forKey: key).map {
                    try JSONDecoder().decode([FactoryWorkflow].self, from: $0)
                } ?? []
            let previous = draft
            var snapshot = completed ?? draft
            snapshot.id = UUID()
            latest.append(snapshot)
            UserDefaults.standard.set(try JSONEncoder().encode(latest), forKey: key)
            templates = latest
            if completed == nil {
                storeDraft(previous, remove: true)
                draft = snapshot
            }
            message = "Saved \(snapshot.name) · v\(version(snapshot)) on this Mac."
        } catch { message = "Couldn’t save this version. Existing templates were left intact." }
    }
    @MainActor private static var active = Set<String>()
    private func persist(_ value: Submission?) {
        pending = value
        UserDefaults.standard.set(
            value.flatMap { try? JSONEncoder().encode($0) }, forKey: storage + ".pending")
    }
    private func launch() {
        guard !busy, blocker == nil, pending?.releasing != true,
            let stages = try? draft.plan(agents: agents)
        else {
            return
        }
        let destination = TaskComposerDestination(control: control)
        var submission = pending ?? Submission(key: UUID(), draft: draft, started: Date())
        guard submission.draft == draft else { return }
        let data = UserDefaults.standard.data(forKey: storage + ".pending")
        let saved = data.flatMap { try? JSONDecoder().decode(Submission.self, from: $0) }
        guard
            data == nil
                ? pending == nil
                : (saved != nil && saved?.key == pending?.key && saved?.releasing == false),
            Self.active.insert(storage).inserted
        else {
            message = "Another launch is recorded. Reopen Workflows to inspect it."
            return
        }
        if pending == nil { storeDraft(draft) }
        busy = true
        message = ""
        persist(submission)
        Task { @MainActor in
            defer {
                Self.active.remove(storage)
                busy = false
                reviewing = false
            }
            let root = await destination.launchFactory(
                submission.draft, stages: stages, key: submission.key
            ) { id in
                if !submission.ids.contains(id) {
                    submission.ids.append(id)
                    persist(submission)
                }
            } releasing: {
                submission.releasing = true
                persist(submission)
            }
            guard let root else {
                // The quick plan is hidden while a launch is unconfirmed; the full editor offers the safe retry.
                quick = false
                message = "Launch not confirmed. Inspect the recorded tasks before retrying."
                return
            }
            UserDefaults.standard.set(
                try? JSONEncoder().encode(submission), forKey: storage + ".run." + root)
            state.recordLatest(try? JSONEncoder().encode(submission), scope: scope)
            persist(nil)
            storeDraft(submission.draft, remove: true)
            message = ""
            focusedRun = submission.key
            control.refreshGlobalKanban()
            building = false
            project = nil
            owner = nil
            query = ""
            filter = "All"
            runs.insert(submission, at: 0)
            run = nil
            selected = KanbanTaskIdentity(boardSlug: "default", taskID: root)
        }
    }
}

/// Each column represents one stage. Parallel agents share a column and rejoin before the next stage.
/// A workflow's shape at row size: one face per step, stacked where work runs in parallel.
private struct FactoryTrail: View {
    let workflow: FactoryWorkflow
    let choices: [BotChatChoice]
    /// Task status in launch order; empty before a launch.
    var states: [String?] = []
    private let limit = 4

    private struct Stop: Identifiable {
        let id: Int
        let owner: String
        let kind: StudioStep.Kind
    }

    private var columns: [[Stop]] {
        var next = 0
        func stop(_ owner: String, _ kind: StudioStep.Kind) -> Stop {
            defer { next += 1 }
            return Stop(id: next, owner: owner.isEmpty ? workflow.agent : owner, kind: kind)
        }
        var result = [[stop(workflow.agent, .instruction)]]
        for step in workflow.flow.steps {
            var column = [stop(step.assignee, step.kind)]
            if step.kind == .parallel { column.append(stop(step.alternateAssignee, step.kind)) }
            result.append(column)
        }
        return result
    }

    var body: some View {
        let columns = columns
        HStack(spacing: 0) {
            ForEach(Array(columns.prefix(limit).enumerated()), id: \.offset) { index, column in
                if index > 0 { link(columns[index - 1].count, column.count) }
                VStack(spacing: 2) { ForEach(column) { face($0) } }
            }
            if columns.count > limit {
                Text("+\(columns.count - limit)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(.leading, 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(columns.count == 1 ? "1 step" : "\(columns.count) steps")
        .help(columns.count == 1 ? "1 step" : "\(columns.count) steps")
    }

    private func link(_ left: Int, _ right: Int) -> some View {
        Canvas { context, size in
            func ends(_ count: Int) -> [CGFloat] {
                count == 1 ? [size.height / 2] : [size.height / 2 - 10, size.height / 2 + 10]
            }
            var path = Path()
            for from in ends(left) {
                for to in ends(right) {
                    path.move(to: CGPoint(x: 1, y: from))
                    path.addCurve(
                        to: CGPoint(x: size.width - 1, y: to), control1: CGPoint(x: size.width / 2, y: from),
                        control2: CGPoint(x: size.width / 2, y: to))
                }
            }
            context.stroke(path, with: .color(Color.dockSecondaryText.opacity(0.6)), lineWidth: 1)
        }.frame(width: 12, height: 38)
    }

    @ViewBuilder private func face(_ stop: Stop) -> some View {
        ZStack {
            if stop.kind == .approval || stop.kind == .condition {
                DockIcon(stop.kind == .approval ? .checkCircle : .gitBranch, size: 16, color: Color.dockSecondaryText)
            } else if let choice = choices.first(where: { $0.bot.id == stop.owner }) {
                BotAvatarView(bot: choice.bot, imageData: choice.avatar, size: 18, animated: false)
            } else {
                Circle().strokeBorder(Color.dockSecondaryText, lineWidth: 1).frame(width: 10, height: 10)
            }
        }
        .frame(width: 18, height: 18)
        .overlay(alignment: .bottomTrailing) {
            if states.indices.contains(stop.id), let tint = tint(states[stop.id]) {
                Circle().fill(tint).frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 1))
            }
        }
    }

    private func tint(_ state: String?) -> Color? {
        switch state {
        case "done": .dockSuccess
        case "running", "review": .dockAccent
        case "blocked", "failed": .dockWarning
        default: nil
        }
    }
}

private struct FactoryRoute: View {
    let workflow: FactoryWorkflow
    let select: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: UUID?

    var body: some View {
        let steps = workflow.flow.steps
        let count = steps.count + 1
        let split = steps.contains { $0.kind == .parallel }
        GeometryReader { bounds in
            let pitch = min(210, max(84, bounds.size.width / CGFloat(count)))
            let width = CGFloat(count) * pitch
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        station(workflow.id, 1, workflow.agent, nil, .instruction).frame(width: pitch).id(workflow.id)
                        ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                            station(
                                step.id, index + 2, step.assignee,
                                step.kind == .parallel ? step.alternateAssignee : nil, step.kind
                            )
                            .frame(width: pitch).id(step.id)
                        }
                    }
                    .frame(width: width, height: bounds.size.height)
                    .background {
                        Canvas { context, size in
                            let mid = size.height / 2 - 12
                            for i in 1..<count {
                                let x = CGFloat(i) * pitch
                                let left = i > 1 && steps[i - 2].kind == .parallel
                                let right = steps[i - 1].kind == .parallel
                                var path = Path()
                                for side in [-1.0, 1.0] as [CGFloat] {
                                    let fork = side < 0 ? left : right
                                    for dy in fork ? [-32.0, 32.0] : [0.0] {
                                        path.move(to: CGPoint(x: x, y: mid))
                                        path.addCurve(
                                            to: CGPoint(x: x + side * pitch / 2, y: mid + dy),
                                            control1: CGPoint(x: x + side * pitch * 0.22, y: mid),
                                            control2: CGPoint(x: x + side * pitch * 0.15, y: mid + dy))
                                    }
                                }
                                context.stroke(path, with: .color(Color.dockAccent.opacity(0.62)), lineWidth: 1.6)
                                context.fill(
                                    Path(ellipseIn: CGRect(x: x - 3, y: mid - 3, width: 6, height: 6)),
                                    with: .color(Color.dockAccent))
                            }
                        }
                    }
                    .frame(minWidth: bounds.size.width)
                }
            }
        }.frame(height: split ? 174 : 118)
            .background {
                Canvas { context, size in
                    for x in stride(from: 8.0, to: size.width, by: 16) {
                        for y in stride(from: 8.0, to: size.height, by: 16) {
                            context.fill(
                                Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                                with: .color(Color.dockSecondaryText.opacity(0.24)))
                        }
                    }
                }.background(Color.dockAccent.opacity(0.045))
            }.clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func station(_ id: UUID, _ number: Int, _ owner: String, _ other: String?, _ kind: StudioStep.Kind)
        -> some View
    {
        let active = hover == id
        return Button {
            select()
        } label: {
            VStack(spacing: 6) {
                VStack(spacing: 12) {
                    face(owner, kind, active, number, false)
                    if let other { face(other, kind, active, number, true) }
                }.scaleEffect(hover == id && !reduceMotion ? 1.08 : 1)
                Text(
                    ([1: "Plan", 2: "Build", 3: "Checks"][number] ?? "Summary")
                )
                .dockFont(.metadata, weight: .semibold).foregroundStyle(
                    active ? Color.dockAccent : Color.dockSecondaryText
                )
                .lineLimit(1).frame(height: 18)
            }.dockPadding(DockSpacing.micro).contentShape(Rectangle())
        }.buttonStyle(.dockHover).accessibilityLabel("Use this template")
            .onHover { inside in hover = inside ? id : (hover == id ? nil : hover) }
            .animation(DockMotion.animation(reduceMotion: reduceMotion), value: active)
    }

    private func face(_ owner: String, _ kind: StudioStep.Kind, _ active: Bool, _ number: Int, _ alternate: Bool)
        -> some View
    {
        let agent = owner.isEmpty ? workflow.agent : owner
        return ZStack {
            Circle().fill(Color.dockSurface2)
            Circle().strokeBorder(active ? Color.dockAccent : Color.dockBorder, lineWidth: active ? 2 : 1)
            DockIcon(
                alternate ? .testTube : ([1: Ph.blueprint, 2: .code, 3: .magnifyingGlass][number] ?? .fileText),
                size: 24, color: Color.dockAccent)
        }.frame(width: 52, height: 52)
    }
}
