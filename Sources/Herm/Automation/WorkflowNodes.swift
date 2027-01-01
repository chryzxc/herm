import SwiftUI

extension StudioStep.Kind {
    fileprivate var icon: Ph {
        switch self {
        case .instruction: .textT
        case .condition: .gitBranch
        case .parallel: .arrowsSplit
        case .approval: .checkCircle
        }
    }
}

struct WorkflowNodes: View {
    @Binding var flow: StudioFlow
    let trigger: String
    let prompt: String
    let destination: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: UUID?
    @FocusState private var alternate: UUID?

    var body: some View {
        VStack(spacing: 0) {
            endpoint(.clock, "Schedule", trigger)
            Rectangle().fill(Color.dockBorder).frame(width: 1, height: 10)
            endpoint(.textT, "Prompt", prompt)
            port(after: nil, label: "prompt")
            ForEach($flow.steps) { $step in
                let id = step.id
                if let index = flow.steps.firstIndex(where: { $0.id == id }) {
                    node($step, index: index)
                    port(after: id, label: "step \(index + 1)")
                }
            }
            endpoint(.paperPlaneTilt, "Deliver to", destination)
        }
        .animation(
            DockMotion.animation(reduceMotion: reduceMotion), value: flow.steps.map(\.id))
    }

    private func endpoint(_ icon: Ph, _ name: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            DockIcon(icon, size: 16, color: Color.dockSecondaryText)
            Text(name).fontWeight(.medium).fixedSize()
            Text(value.isEmpty ? "Not set" : value).lineLimit(2).foregroundStyle(Color.dockSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading).help(value)
        }.padding(.horizontal, 8).frame(minHeight: 28).accessibilityElement(children: .combine)
    }

    private func port(after anchor: UUID?, label: String) -> some View {
        StudioPort(label: label, empty: flow.steps.isEmpty) { kind in
            let step = StudioStep(kind: kind)
            flow.insert(step, after: anchor)
            focused = step.id
        } connect: { id in
            guard id != anchor, flow.steps.contains(where: { $0.id == id }) else { return false }
            flow.move(id, after: anchor)
            return true
        }
    }

    private func node(_ binding: Binding<StudioStep>, index: Int) -> some View {
        let step = binding.wrappedValue
        let id = step.id
        let title = "\(index + 1). \(step.kind.rawValue)"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    DockIcon(.dotsSixVertical, size: 14, color: Color.dockSecondaryText)
                    DockIcon(step.kind.icon, size: 16, color: Color.dockAccent)
                    Text(title).fontWeight(.semibold)
                }.contentShape(Rectangle()).draggable(id.uuidString).help("Drag to a + port to move this step")
                Spacer(minLength: 0)
                DockToolGroup {
                    DockIconButton(icon: .arrowUp, label: "Move \(title) earlier") {
                        flow.move(id, after: index > 1 ? flow.steps[index - 2].id : nil)
                    }.disabled(index == 0)
                    DockIconButton(icon: .arrowDown, label: "Move \(title) later") {
                        flow.move(id, after: flow.steps[index + 1].id)
                    }.disabled(index + 1 >= flow.steps.count)
                    DockIconButton(icon: .trash, label: "Remove \(title)") { flow.steps.removeAll { $0.id == id } }
                }
            }
            if step.kind != .parallel {
                TextField(step.label, text: binding.text, axis: .vertical).lineLimit(1...4)
                    .focused($focused, equals: id).accessibilityLabel("\(title), \(step.label)")
            }
            if step.kind == .parallel || step.kind == .condition {
                branches(binding, parallel: step.kind == .parallel)
            }
        }.dockCard(padding: 8, isActive: focused == id || alternate == id)
    }

    private func branches(_ step: Binding<StudioStep>, parallel: Bool) -> some View {
        let id = step.wrappedValue.id
        return VStack(spacing: 2) {
            fork(parallel: parallel)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(parallel ? "Branch A" : "If true").foregroundStyle(Color.dockSecondaryText)
                    if parallel {
                        TextField("First branch", text: step.text, axis: .vertical).focused($focused, equals: id)
                    } else {
                        Text("Continue").fontWeight(.medium)
                    }
                }.frame(maxWidth: parallel ? .infinity : 86, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(parallel ? "Branch B" : "Otherwise").foregroundStyle(Color.dockSecondaryText)
                    TextField(parallel ? "Second branch" : "Stop", text: step.alternate, axis: .vertical)
                        .focused($alternate, equals: id).accessibilityLabel(parallel ? "Second branch" : "Otherwise")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.lineLimit(1...4).fixedSize(horizontal: false, vertical: true)
            if parallel { fork(parallel: true).rotationEffect(.degrees(180)) }
        }
    }

    private func fork(parallel: Bool) -> some View {
        Canvas { context, size in
            let mid = size.width / 2
            let leftWidth = parallel ? mid - 5 : 86
            for end in [leftWidth / 2, (size.width + leftWidth + 10) / 2] {
                var path = Path()
                path.move(to: CGPoint(x: mid, y: 0))
                path.addCurve(
                    to: CGPoint(x: end, y: 12), control1: CGPoint(x: mid, y: 10), control2: CGPoint(x: end, y: 2))
                context.stroke(path, with: .color(.dockSecondaryText), lineWidth: 1)
                context.fill(Path(ellipseIn: CGRect(x: end - 2, y: 10, width: 4, height: 4)), with: .color(.dockAccent))
            }
        }.frame(height: 14).accessibilityHidden(true)
    }
}

private struct StudioPort: View {
    let label: String
    let empty: Bool
    let insert: (StudioStep.Kind) -> Void
    let connect: (UUID) -> Bool
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            wire
            DockMenu(outlined: empty) {
                ForEach(StudioStep.Kind.allCases, id: \.self) { kind in
                    Button {
                        insert(kind)
                    } label: {
                        HStack(spacing: 6) {
                            DockIcon(kind.icon, size: 15)
                            Text(kind.rawValue)
                            if kind != .instruction {
                                Text("Draft only").foregroundStyle(Color.dockSecondaryText)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    DockIcon(.plusCircle, size: 18, color: Color.dockAccent)
                    if empty { Text("Add a step or branch") }
                }.frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
            }.fixedSize()
                .accessibilityLabel("Insert step after \(label)").help("Insert or drop a step after \(label)")
            wire
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
        .background(targeted ? Color.dockAccent.opacity(0.14) : Color.clear)
        .dropDestination(for: String.self) { values, _ in
            guard values.count == 1, let value = values.first, let id = UUID(uuidString: value) else { return false }
            return connect(id)
        } isTargeted: {
            targeted = $0
        }
    }

    private var wire: some View {
        Rectangle().fill(targeted ? Color.dockAccent : Color.dockBorder).frame(width: targeted ? 3 : 1, height: 5)
    }
}
/// The workflow read top to bottom: one rail, an agent at each stop, and a fork where two work at once.
struct FactorySteps: View {
    @Binding var workflow: FactoryWorkflow
    let choices: [BotChatChoice]
    let firstPrompt: String
    @FocusState private var focused: UUID?
    @State private var target: UUID?

    private let node: CGFloat = 28
    private let gap: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stop(
                1, id: workflow.id, kind: .instruction, owner: $workflow.agent, empty: "Choose agent", drag: false
            ) {
                if !workflow.flow.steps.isEmpty {
                    actions(1) { insertMenu(after: nil) }
                }
            } fields: {
                FactoryInstruction(prompt: firstPrompt, text: $workflow.objective, lines: 3)
            }
            ForEach($workflow.flow.steps) { $step in
                if let index = workflow.flow.steps.firstIndex(where: { $0.id == step.id }) {
                    stop(
                        index + 2, id: step.id, kind: step.kind, owner: $step.assignee, empty: "Same as step 1",
                        drag: true
                    ) {
                        actions(index + 2) { stepMenu(step, index: index) }
                    } fields: {
                        fields($step)
                    }
                }
            }
            add
        }
    }

    private func stop<Actions: View, Fields: View>(
        _ number: Int, id: UUID, kind: StudioStep.Kind, owner: Binding<String>, empty: String, drag: Bool,
        @ViewBuilder actions: () -> Actions, @ViewBuilder fields: () -> Fields
    ) -> some View {
        let marker = marker(number, kind, owner.wrappedValue)
        return HStack(alignment: .top, spacing: gap) {
            if drag {
                marker.draggable(id.uuidString).help("Drag onto another step to move it after that step")
            } else {
                marker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    switch kind {
                    case .instruction: picker("Step \(number) agent", empty, owner)
                    case .parallel: Text("At the same time").fontWeight(.semibold)
                    case .approval: Text("Approval").fontWeight(.semibold)
                    case .condition: Text("Condition").fontWeight(.semibold)
                    }
                    Spacer(minLength: 0)
                    Text(kind == .approval || kind == .condition ? "Step \(number), draft only" : "Step \(number)")
                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).fixedSize()
                    actions()
                }.frame(minHeight: node)
                fields()
            }
        }
        .dockPadding(.bottom, 20)
        .background(alignment: .topLeading) {
            Rectangle().fill(target == id ? Color.dockAccent : Color.dockBorder)
                .frame(width: target == id ? 3 : 1).frame(width: node)
                .dockPadding(.top, node + 4).dockPadding(.bottom, 4)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { values, _ in
            drop(values, after: id == workflow.id ? nil : id)
        } isTargeted: { inside in
            target = inside ? id : (target == id ? nil : target)
        }
    }

    @ViewBuilder private func fields(_ step: Binding<StudioStep>) -> some View {
        let id = step.wrappedValue.id
        switch step.wrappedValue.kind {
        case .instruction:
            FactoryInstruction(prompt: "What should happen next?", text: step.text, lines: 2).focused(
                $focused, equals: id)
        case .parallel:
            VStack(alignment: .leading, spacing: 12) {
                lane("First agent", "First task", step.assignee, step.text, reach: 6).focused($focused, equals: id)
                lane("Second agent", "Second task", step.alternateAssignee, step.alternate, reach: 12)
            }
        case .approval:
            FactoryInstruction(prompt: "Who approves before this continues?", text: step.text).focused(
                $focused, equals: id)
        case .condition:
            Text("Continue only if").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            FactoryInstruction(prompt: "All checks pass", text: step.text).focused($focused, equals: id)
            Text("Otherwise, stop and").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                .dockPadding(.top, DockSpacing.micro)
            FactoryInstruction(prompt: "Report what failed", text: step.alternate)
        }
    }

    private func lane(
        _ label: String, _ prompt: String, _ owner: Binding<String>, _ text: Binding<String>, reach: CGFloat
    ) -> some View {
        HStack(alignment: .top, spacing: gap) {
            marker(0, .instruction, owner.wrappedValue)
            VStack(alignment: .leading, spacing: 6) {
                picker(label, "Same as step 1", owner).frame(minHeight: node)
                FactoryInstruction(prompt: prompt, text: text, lines: 2)
            }
        }
        // Leaves the main rail and lands on this agent.
        .background(alignment: .topLeading) {
            Canvas { context, size in
                var path = Path()
                path.move(to: CGPoint(x: 0.5, y: 0))
                path.addQuadCurve(
                    to: CGPoint(x: size.width, y: size.height), control: CGPoint(x: 0.5, y: size.height))
                context.stroke(path, with: .color(Color.dockBorder), lineWidth: 1)
            }
            .frame(width: node / 2 + gap - 4, height: node / 2 + reach)
            .offset(x: -(node / 2 + gap), y: -reach)
            .accessibilityHidden(true)
        }
    }

    private func picker(_ label: String, _ empty: String, _ owner: Binding<String>) -> some View {
        FactoryAgentPicker(
            label: label, empty: empty, choices: choices, selection: owner,
            inherited: empty == "Choose agent" ? "" : workflow.agent, showsFace: false
        ).dockPadding(.leading, -DockSpacing.control)
    }

    private func marker(_ number: Int, _ kind: StudioStep.Kind, _ owner: String) -> some View {
        let agent = owner.isEmpty ? workflow.agent : owner
        return ZStack {
            if kind != .instruction {
                Circle().strokeBorder(Color.dockBorder, lineWidth: 1)
                DockIcon(kind.icon, size: 15, color: Color.dockSecondaryText)
            } else if let choice = choices.first(where: { $0.bot.id == agent }) {
                BotAvatarView(bot: choice.bot, imageData: choice.avatar, size: node, animated: false)
            } else {
                Circle().strokeBorder(
                    Color.dockSecondaryText, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                DockIcon(.robot, size: 15, color: Color.dockSecondaryText)
            }
        }.frame(width: node, height: node).contentShape(Circle()).accessibilityHidden(true)
    }

    private var add: some View {
        HStack(alignment: .top, spacing: gap) {
            DockIcon(.plus, size: 14, color: Color.dockSecondaryText).frame(width: node, height: node)
                .accessibilityHidden(true)
            DockChipFlow(spacing: 6) {
                Button("Add step") { insert(.instruction, after: workflow.flow.steps.last?.id) }
                    .buttonStyle(.dockSecondary)
                Button("Add two at once") { insert(.parallel, after: workflow.flow.steps.last?.id) }
                    .buttonStyle(.dockSecondary).help("Two agents work at the same time, then the next step starts")
                DockMenu(outlined: false) {
                    Button("Approval (draft only)") { insert(.approval, after: workflow.flow.steps.last?.id) }
                    Button("Condition (draft only)") { insert(.condition, after: workflow.flow.steps.last?.id) }
                } label: {
                    DockMenuLabel("More").dockHoverInset()
                }
            }
        }
    }

    private func actions<Items: View>(_ number: Int, @ViewBuilder items: @escaping () -> Items) -> some View {
        DockMenu {
            items()
        } label: {
            DockIcon(.dotsThree, size: 18).frame(width: 28, height: 28).contentShape(Rectangle())
        }.fixedSize().accessibilityLabel("Step \(number) actions")
    }

    @ViewBuilder private func insertMenu(after id: UUID?) -> some View {
        Button("Insert step below") { insert(.instruction, after: id) }
        Button("Insert two at once below") { insert(.parallel, after: id) }
    }

    @ViewBuilder private func stepMenu(_ step: StudioStep, index: Int) -> some View {
        let steps = workflow.flow.steps
        insertMenu(after: step.id)
        Divider()
        Button("Move up") { workflow.flow.move(step.id, after: index > 1 ? steps[index - 2].id : nil) }
            .disabled(index == 0)
        Button("Move down") {
            if steps.indices.contains(index + 1) { workflow.flow.move(step.id, after: steps[index + 1].id) }
        }.disabled(index + 1 >= steps.count)
        Button("Duplicate") {
            workflow.flow.insert(
                StudioStep(
                    assignee: step.assignee, alternateAssignee: step.alternateAssignee, kind: step.kind,
                    text: step.text, alternate: step.alternate), after: step.id)
        }
        Divider()
        Button("Remove step", role: .destructive) { workflow.flow.steps.removeAll { $0.id == step.id } }
    }

    private func insert(_ kind: StudioStep.Kind, after id: UUID?) {
        let step = StudioStep(kind: kind)
        workflow.flow.insert(step, after: id)
        Task { @MainActor in focused = step.id }
    }

    private func drop(_ values: [String], after anchor: UUID?) -> Bool {
        guard values.count == 1, let id = values.first.flatMap(UUID.init(uuidString:)), id != anchor,
            workflow.flow.steps.contains(where: { $0.id == id })
        else { return false }
        workflow.flow.move(id, after: anchor)
        return true
    }
}

struct FactoryAgentPicker: View {
    let label: String
    let empty: String
    let choices: [BotChatChoice]
    @Binding var selection: String
    /// Agent this step uses when nothing is selected.
    var inherited = ""
    /// Off where the agent's face already sits beside the picker.
    var showsFace = true

    var body: some View {
        DockMenu(outlined: false) {
            DockMenuCheckRow(title: empty, isSelected: selection.isEmpty) { selection = "" }
            BotChatPickerRows(rows: choices) { choice in
                DockMenuCheckRow(
                    title: choice.bot.name, isSelected: choice.bot.id == selection,
                    leading: AnyView(
                        BotAvatarView(bot: choice.bot, imageData: choice.avatar, size: 18, animated: false))
                ) {
                    selection = choice.bot.id
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let choice = choices.first(where: { $0.bot.id == (selection.isEmpty ? inherited : selection) }) {
                    if showsFace {
                        BotChatChoiceLabel(choice: choice).lineLimit(1)
                    } else {
                        Text(choice.bot.name).fontWeight(.semibold).lineLimit(1)
                    }
                } else {
                    Text(selection.isEmpty ? empty : "Unavailable").foregroundStyle(Color.dockSecondaryText)
                }
                DockIcon(.caretDown, size: 12, color: Color.dockSecondaryText)
            }.dockHoverInset()
        }.help(label.isEmpty ? empty : label)
    }
}

struct FactoryInstruction: View {
    let prompt: String
    @Binding var text: String

    var lines = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(prompt).foregroundStyle(Color.dockSecondaryText).lineLimit(lines)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            TextField("", text: $text, axis: .vertical).accessibilityLabel(prompt)
                .textFieldStyle(.plain).lineLimit(lines...6)
        }
        .dockPadding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.dockSecondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
