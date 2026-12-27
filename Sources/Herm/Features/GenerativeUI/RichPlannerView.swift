import SwiftUI

struct RichPlannerView: View {
    let plan: RichPlanner
    let blockID: String
    @ObservedObject var state: RichArtifactPresentationState
    @State private var filter = RichPlanner.Filter.all
    @State private var editing: Editor?
    @State private var title = ""
    @State private var minutes = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    private enum Editor: Equatable {
        case add(Int)
        case item(String)
    }

    private var draft: RichPlanner.Draft { state.snapshot.planners[blockID] ?? .init() }

    var body: some View {
        let rows = plan.rows(draft, filter: filter)
        let count = plan.items.count + draft.added.count - draft.removed.count
        let checked = draft.done.count
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            HStack(spacing: DockSpacing.control) {
                DockProgressBar(fraction: count > 0 ? Double(checked) / Double(count) : 0)
                Text("\(checked) of \(count) checked locally")
                    .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
            }
            HStack(spacing: DockSpacing.control) {
                DockSegmentedPicker(selection: $filter, options: [(.all, "All"), (.open, "Open"), (.done, "Done")])
                    .accessibilityLabel("Filter plan")
                Spacer(minLength: 0)
                DockCopyButton(
                    plan.text(draft), label: "Copy plan", accessibilityLabel: "Copy full edited plan",
                    presentation: .toolbarIcon)
            }
            if let error, editing == nil {
                Text(error).dockFont(.body).foregroundStyle(Color.dockDestructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.sections.indices, id: \.self) { index in
                section(index, items: rows[index], canAdd: count < RichPlanner.limit)
            }
            if filter != .all && rows.allSatisfy(\.isEmpty) {
                Text(filter == .open ? "No open items" : "No checked items")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            }
        }
        .dockButtonSize(.compact)
        .onChange(of: filter) { cancel() }
        .onChange(of: state.snapshot.planners[blockID]) { _, value in
            if value == nil {
                filter = .all
                cancel()
            }
        }
    }

    @ViewBuilder private func section(_ index: Int, items: [RichPlanner.Item], canAdd: Bool) -> some View {
        let group = plan.sections[index]
        if filter == .all || !items.isEmpty {
            VStack(alignment: .leading, spacing: DockSpacing.tight) {
                HStack(spacing: DockSpacing.control) {
                    Text(group).dockFont(.rowTitle, weight: .semibold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if !items.isEmpty && items.allSatisfy({ $0.minutes != nil }) {
                        Text("\(items.compactMap(\.minutes).reduce(0, +)) min")
                            .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                            .fixedSize()
                    }
                    if filter != .done && !items.isEmpty {
                        DockIconButton(icon: .plus, label: "Add item to \(group)", hasBackground: false) {
                            edit(.add(index), value: "")
                        }.disabled(!canAdd)
                    }
                }
                Divider()
                ForEach(items) { item in
                    if editing == .item(item.id) {
                        editor
                    } else {
                        row(item, group: index)
                    }
                }
                if editing == .add(index) {
                    editor
                } else if items.isEmpty && filter == .all && canAdd {
                    Button("Add item") { edit(.add(index), value: "") }.buttonStyle(.dockLink)
                }
            }
        }
    }

    private func row(_ item: RichPlanner.Item, group: Int) -> some View {
        let done = draft.done.contains(item.id)
        let starred = draft.starred.contains(item.id)
        return HStack(alignment: .top, spacing: DockSpacing.tight) {
            Toggle(isOn: Binding(get: { done }, set: { update(.check(item.id, $0)) })) {
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    Text(item.title).strikethrough(done)
                        .fontWeight(starred ? .semibold : .regular)
                        .foregroundStyle(done ? Color.dockSecondaryText : Color.dockPrimaryText)
                    if let detail = item.detail {
                        Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.dockCheckbox)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            if let minutes = item.minutes {
                Text("\(minutes) min").dockFont(.metadata).monospacedDigit()
                    .foregroundStyle(Color.dockSecondaryText).fixedSize().frame(minHeight: 28)
            }
            DockToolGroup {
                Button {
                    update(.star(item.id, !starred))
                } label: {
                    DockIcon(
                        .star, size: 14, weight: starred ? .fill : .regular,
                        color: starred ? .dockAccent : .dockMetadataText
                    )
                    .dockButtonMetrics().dockIconOnlyAction()
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel(starred ? "Unstar \(item.title)" : "Star \(item.title)")
                .accessibilityAddTraits(starred ? .isSelected : [])
                .help(starred ? "Remove priority" : "Prioritize within this group")
                DockMenu {
                    Button("Edit item", icon: .pencilSimple) {
                        edit(.item(item.id), value: item.title, estimate: item.minutes)
                    }
                    if plan.sections.count > 1 {
                        DockMenu("Move to", icon: .arrowRight) {
                            ForEach(plan.sections.indices, id: \.self) { index in
                                if index != group {
                                    Button(plan.sections[index]) { update(.move(item.id, group: index)) }
                                }
                            }
                        }
                    }
                    Button("Remove from plan", icon: .trash, role: .destructive) { update(.remove(item.id)) }
                } label: {
                    DockIcon(.dotsThree, size: 17, color: .dockSecondaryText)
                        .dockButtonMetrics().dockIconOnlyAction()
                }
                .help("Item actions").accessibilityLabel("Actions for \(item.title)")
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            HStack(spacing: DockSpacing.control) {
                DockTextField("Task name", text: $title)
                    .textFieldStyle(.dockGlass).focused($focused)
                    .accessibilityLabel("Task name")
                    .onSubmit { submit() }
                    .onExitCommand { cancel() }
                    .onAppear { focused = true }
                DockTextField("Minutes", text: $minutes)
                    .textFieldStyle(.dockGlass).frame(width: 80)
                    .accessibilityLabel("Estimated minutes, optional")
                    .onSubmit { submit() }
                    .onExitCommand { cancel() }
            }
            if let error {
                Text(error).dockFont(.body).foregroundStyle(Color.dockDestructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DockSpacing.control) {
                Spacer()
                Button("Cancel") { cancel() }.buttonStyle(.dockSecondary)
                Button("Save") { submit() }.buttonStyle(.dockPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func edit(_ editor: Editor, value: String, estimate: Int? = nil) {
        error = nil
        title = value
        minutes = estimate.map(String.init) ?? ""
        editing = editor
        focused = true
    }

    private func cancel() {
        editing = nil
        error = nil
        title = ""
        minutes = ""
    }

    private func submit() {
        guard let editing else { return }
        guard let input = RichPlanner.input(title) else {
            error = "Use one line of up to 240 characters without private details."
            return
        }
        let duration = minutes.trimmingCharacters(in: .whitespacesAndNewlines)
        let estimate = Int(duration)
        guard duration.isEmpty || (1...1440).contains(estimate ?? 0) else {
            error = "Enter 1–1440 whole minutes or leave the estimate blank."
            return
        }
        switch editing {
        case .add(let group): update(.add(input, group: group, minutes: estimate))
        case .item(let id): update(.edit(id, title: input, minutes: estimate))
        }
        if error == nil { cancel() }
    }

    private func update(_ change: RichPlanner.Change) {
        error =
            state.updatePlanner(plan, blockID: blockID, change: change)
            ? nil : "Couldn’t save this edit. Check the item and the plan’s size."
    }
}
