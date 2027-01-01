import SwiftUI

struct RichOrganizerView: View {
    typealias Item = RichFacts.Item
    let items: [Item]
    let style: RichFacts.Style
    @Environment(\.richGlance) private var glance
    @State private var selected: Set<String> = []
    @State private var filtered = false
    @State private var ordered: [Item] = []
    @State private var days: [String: [Character]] = [:]
    @State private var page = 0
    @State private var hint = 0
    @State private var answer = ""
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            switch style {
            case .habit: habits
            case .shortlist: shortlist
            case .order: priorities
            case .seating, .packing: grouped
            case .spelling: spelling
            case .status: status
            default: EmptyView()
            }
        }.onChange(of: items) { _, _ in
            selected = []
            filtered = false
            ordered = []
            days = [:]
            page = 0
            clearAnswer()
        }
    }

    private func toggle(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { on in
                if on { selected.insert(id) } else { selected.remove(id) }
            })
    }

    private var habits: some View {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return VStack(alignment: .leading, spacing: DockSpacing.control) {
            HStack(spacing: 2) {
                ForEach(names, id: \.self) { day in
                    Text(day).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).frame(maxWidth: .infinity)
                }
            }
            ForEach(items) { item in
                let states = days[item.id] ?? Array(item.value)
                HStack {
                    Text(item.label).fontWeight(.medium)
                    Spacer()
                    Text("\(states.filter { $0 == "1" }.count) / 7").monospacedDigit().foregroundStyle(
                        Color.dockSecondaryText)
                }
                HStack(spacing: 2) {
                    ForEach(names.indices, id: \.self) { i in
                        let state = states[i]
                        Button {
                            var next = states
                            next[i] = state == "-" ? "1" : state == "1" ? "0" : "-"
                            days[item.id] = next
                        } label: {
                            Text(state == "1" ? "✓" : state == "0" ? "×" : "–").fontWeight(.semibold)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(
                                    DockThemeShape(cornerRadius: 6, role: .control)
                                        .fill(state == "1" ? Color.dockSuccess.opacity(0.18) : Color.dockBorderLight))
                        }.buttonStyle(.plain).disabled(glance)
                            .accessibilityLabel(item.label + ", " + names[i])
                            .accessibilityValue(state == "1" ? "Done" : state == "0" ? "Missed" : "Not logged")
                    }
                }
            }
            Text("✓ Done    × Missed    – Not logged").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    @ViewBuilder private var shortlist: some View {
        if !glance {
            Toggle("Selected only (\(selected.count))", isOn: $filtered).toggleStyle(.dockCheckbox)
            Divider()
            if filtered && selected.isEmpty { Text("No options selected").foregroundStyle(Color.dockSecondaryText) }
        }
        ForEach(items.filter { glance || !filtered || selected.contains($0.id) }) { item in
            if glance {
                description(item)
            } else {
                Toggle(isOn: toggle(item.id)) { description(item) }.toggleStyle(.dockCheckbox)
            }
        }
    }

    private func description(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Text(item.label).fontWeight(.semibold)
            Text(item.value).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private var priorities: some View {
        let list = ordered.isEmpty || glance ? items : ordered
        return ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
            HStack(spacing: DockSpacing.control) {
                Text("\(index + 1)").monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                description(item)
                Spacer()
                if !glance {
                    ForEach([-1, 1], id: \.self) { direction in
                        Button {
                            ordered = list
                            ordered.swapAt(index, index + direction)
                        } label: {
                            Image(systemName: direction < 0 ? "arrow.up" : "arrow.down")
                        }
                        .buttonStyle(.dockSecondary).disabled(!list.indices.contains(index + direction))
                        .accessibilityLabel("Move \(item.label) \(direction < 0 ? "up" : "down")")
                    }
                }
            }
            if index + 1 < list.count { Divider() }
        }
    }

    private var grouped: some View {
        let labels = items.reduce(into: [String]()) { if !$0.contains($1.label) { $0.append($1.label) } }
        return ForEach(labels, id: \.self) { name in
            let group = items.filter { $0.label == name }
            if style == .packing {
                HStack {
                    Text(name).fontWeight(.semibold)
                    if !glance {
                        Spacer()
                        let count = group.filter { selected.contains($0.id) }.count
                        Text("\(count) / \(group.count)").monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                    }
                }
                ForEach(group) { item in
                    if glance {
                        Text(item.value)
                    } else {
                        Toggle(item.value, isOn: toggle(item.id)).toggleStyle(.dockCheckbox)
                    }
                }
                if name != labels.last { Divider() }
            } else {
                Text("Row " + name).dockFont(.metadata, weight: .semibold).foregroundStyle(Color.dockSecondaryText)
                HStack(alignment: .top, spacing: DockSpacing.micro) {
                    ForEach(Array(group.enumerated()), id: \.element.id) { i, seat in
                        VStack(spacing: DockSpacing.micro) {
                            Text("\(i + 1)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            Text(seat.value == "-" ? "—" : seat.value).fontWeight(.medium)
                        }.frame(maxWidth: .infinity).dockPadding(.vertical, DockSpacing.control)
                            .background(
                                DockThemeShape(cornerRadius: 8, role: .control)
                                    .fill(seat.value == "-" ? Color.dockBorderLight : Color.dockAccent.opacity(0.1)))
                    }
                }
            }
        }
    }

    private func clearAnswer() {
        hint = 0
        answer = ""
        result = ""
    }

    @ViewBuilder private var spelling: some View {
        if glance {
            ForEach(items) { description($0) }
        } else if items.indices.contains(page) {
            let item = items[page]
            Text("Word \(page + 1) of \(items.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            Text(item.label).dockFont(.rowTitle, weight: .semibold)
            DockChipFlow {
                ForEach(Array(item.value.enumerated()), id: \.offset) { i, letter in
                    Text(i < hint ? String(letter) : "_").frame(width: 23, height: 30).dockWell(.sunken)
                }
            }
            TextField("Spell the word", text: $answer).textFieldStyle(.dockGlass).autocorrectionDisabled()
                .onSubmit { check(item) }
            HStack {
                Button("Check") { check(item) }
                Button("Hint") { hint += 1 }.disabled(hint >= item.value.count)
                Button(page + 1 == items.count ? "Restart" : "Next") {
                    page = (page + 1) % items.count
                    clearAnswer()
                }
            }.buttonStyle(.dockSecondary)
            if !result.isEmpty { Text(result) }
        }
    }

    private func check(_ item: Item) {
        let correct =
            answer.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(item.value)
            == .orderedSame
        result = correct ? "Correct" : "Try again"
        if correct { hint = item.value.count }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            Text(
                "Reported snapshot · \(items.filter { $0.value == "Operational" }.count) of \(items.count) operational"
            )
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            HStack(spacing: DockSpacing.micro) {
                ForEach(items) { item in Capsule().fill(statusColor(item.value)).frame(height: 7) }
            }.accessibilityHidden(true)
            ForEach(items) { item in
                HStack {
                    Text(item.label)
                    Spacer()
                    Circle().fill(statusColor(item.value)).frame(width: 8, height: 8)
                    Text(item.value).fontWeight(.medium)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func statusColor(_ value: String) -> Color {
        switch value {
        case "Operational": .dockSuccess
        case "Degraded": .dockWarning
        case "Outage": .dockDestructive
        default: .dockSecondaryText
        }
    }
}
