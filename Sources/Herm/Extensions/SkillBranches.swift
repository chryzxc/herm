import SwiftUI

struct SkillBranches: View {
    let root: String
    let requirements: [SkillRequirement]
    let inventory: SkillInventory
    @Binding var trace: SkillTrace
    @FocusState private var focused: SkillRequirement?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let step = trace.steps.last
        VStack(alignment: .leading, spacing: 8) {
            Text("Prerequisites").dockFont(.body, weight: .semibold)
            if step != nil {
                Button("Back to \(trace.steps.dropLast().last?.item.name ?? root)") {
                    trace.back()
                    focused = trace.selection
                }.buttonStyle(.dockLink)
            }
            if step != nil || !requirements.isEmpty {
                HStack(spacing: 6) {
                    DockIcon(.treeStructure, size: 16, color: .dockSecondaryText)
                    Text(([root] + trace.steps.map(\.item.name)).joined(separator: " → "))
                        .dockFont(.body, weight: .semibold).textSelection(.enabled)
                }
            }
            if step?.failed == true {
                Text("Preview unavailable for \(step?.item.name ?? root). Go back and inspect the skill again.")
            } else if let step, step.preview == nil {
                DockLoadingIndicator("Inspecting \(step.item.name)…")
            } else if requirements.isEmpty {
                Text("No structured requirements in this preview. Check the instructions for other dependencies.")
            } else {
                tree
            }
        }
        .dockFont(.body)
        .foregroundStyle(Color.dockPrimaryText)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var tree: some View {
        let selectedIndex = trace.selection.flatMap { requirements.firstIndex(of: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(requirements.enumerated()), id: \.element.id) { index, item in
                let selected = trace.selection == item
                let last = item == requirements.last
                let status = inventory.status(item)
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) {
                            trace.selection = selected ? nil : item
                        }
                    } label: {
                        HStack(spacing: 8) {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    title(item)
                                    Spacer(minLength: 8)
                                    indicator(status)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    title(item)
                                    indicator(status)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            DockIcon(selected ? .caretDown : .caretRight, size: 12, color: .dockSecondaryText)
                        }.dockListRow(isHighlighted: selected || focused == item)
                    }
                    .buttonStyle(.dockHover)
                    .focused($focused, equals: item)
                    .accessibilityLabel("\(item.kind.rawValue) \(item.name), \(status.rawValue)")
                    .accessibilityValue(selected ? "Evidence expanded" : "Evidence collapsed")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .dockPadding(.leading, 24)
                    .background { branch(selected: selected, last: last, onPath: index <= (selectedIndex ?? -1)) }
                    if selected {
                        evidence(item, status: status)
                            .dockPadding(.leading, 36).dockPadding(.vertical, 8)
                            .background(alignment: .leading) {
                                if !last { Color.dockBorderStrong.frame(width: 1).offset(x: 7.5) }
                            }
                    }
                }
            }
        }
    }

    private func branch(selected: Bool, last: Bool, onPath: Bool) -> some View {
        GeometryReader { proxy in
            let middle = proxy.size.height / 2
            Path { path in
                path.move(to: CGPoint(x: 8, y: 0))
                path.addLine(to: CGPoint(x: 8, y: last ? middle : proxy.size.height))
                path.move(to: CGPoint(x: 8, y: middle))
                path.addLine(to: CGPoint(x: 24, y: middle))
            }.stroke(Color.dockBorderStrong, lineWidth: 1)
            if onPath {
                Path { path in
                    path.move(to: CGPoint(x: 8, y: 0))
                    path.addLine(to: CGPoint(x: 8, y: selected ? middle : proxy.size.height))
                    if selected { path.addLine(to: CGPoint(x: 24, y: middle)) }
                }.stroke(Color.dockAccent, lineWidth: 2)
            }
        }.accessibilityHidden(true)
    }

    private func title(_ item: SkillRequirement) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name).dockFont(.body, weight: focused == item ? .semibold : .medium)
            Text(item.kind.rawValue).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private func indicator(_ status: SkillInventory.Status) -> some View {
        let uncertain = status == .unknown || status == .unavailable || status == .checking
        let color = uncertain ? Color.dockSecondaryText : (status == .enabled ? Color.dockSuccess : Color.dockWarning)
        return HStack(spacing: 4) {
            DockIcon(uncertain ? .question : (status == .enabled ? .checkCircle : .warningCircle), size: 14)
            Text(status.rawValue)
        }.foregroundStyle(color)
    }

    private func evidence(_ item: SkillRequirement, status: SkillInventory.Status) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(trace.steps.last?.item.name ?? root) declares \(item.name) in \(item.field).")
                .textSelection(.enabled)
            switch status {
            case .unavailable:
                Text(item.kind == .skill ? "Refresh Skills to check installation." : "Refresh Tools to check access.")
            case .checking: Text("Checking this profile’s toolsets…")
            case .unknown: Text("The profile inventory doesn’t report installed commands.")
            case .missing: Text("No matching ID in this profile’s installed skills.")
            case .unlisted: Text("No matching \(item.kind.rawValue.lowercased()) in this profile’s toolsets.")
            default:
                if item.kind == .skill {
                    Text("Installed in this profile, \(status.rawValue.lowercased()).")
                } else {
                    ForEach(inventory.providers(item)) { provider in
                        let state = !provider.enabled ? "Disabled" : (provider.configured ? "Enabled" : "Needs setup")
                        Text("Toolset \(provider.id): \(state)").textSelection(.enabled)
                        if item.kind == .toolset {
                            Text(provider.tools.isEmpty ? "No tools reported." : provider.tools.joined(separator: ", "))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            if item.kind == .skill {
                if trace.contains(item.name, root: root) {
                    Text("Already on this path. Following it would repeat the cycle.")
                } else {
                    Button("Inspect prerequisites") { trace.follow(item, root: root) }
                        .buttonStyle(.dockLink).accessibilityLabel("Inspect prerequisites for \(item.name)")
                }
            }
        }.foregroundStyle(Color.dockSecondaryText)
    }
}
