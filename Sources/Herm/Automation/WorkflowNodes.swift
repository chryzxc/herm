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
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: flow.steps.map(\.id))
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
                            if kind != .instruction { Text("Draft only").foregroundStyle(Color.dockSecondaryText) }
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
