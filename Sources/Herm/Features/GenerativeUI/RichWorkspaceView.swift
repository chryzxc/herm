import SwiftUI

struct RichWorkspaceView: View {
    typealias Item = RichFacts.Item
    let items: [Item]
    let style: RichFacts.Style
    @Environment(\.richGlance) private var glance
    @State private var checked: Set<String> = []
    @State private var selection: String?
    @State private var answer = ""
    @State private var feedback = ""

    private var current: Item? { items.first { $0.id == selection } ?? items.first }
    private var labels: [String] { items.reduce(into: []) { if !$0.contains($1.label) { $0.append($1.label) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            if glance && [.quiz, .match, .tabs, .breadcrumb, .recipe].contains(style) {
                ForEach(items) { item in entry(item) }
            } else {
                switch style {
                case .month: month
                case .week:
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), alignment: .topLeading)]) {
                        ForEach(items) { item in
                            entry(item).frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
                                .dockPadding(DockSpacing.control).dockWell(.sunken)
                        }
                    }
                case .quiz: quiz
                case .match: matching
                case .tabs, .breadcrumb: navigation
                case .recipe: ingredients
                case .org: organization
                case .pros: arguments
                case .swimlane: lanes
                case .release: releases
                default: reading
                }
            }
        }.onChange(of: items) { _, _ in reset() }
            .onChange(of: style) { _, _ in reset() }
    }

    private func reset() {
        checked.removeAll()
        selection = nil
        answer = ""
        feedback = ""
    }

    private func entry(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Text(item.label).fontWeight(.semibold)
            Text(item.value).foregroundStyle(Color.dockSecondaryText)
        }.textSelection(.enabled)
    }

    @ViewBuilder private var month: some View {
        if let label = items.first?.label, let date = RichFacts.date(label) {
            let calendar = Calendar(identifier: .gregorian)
            let offset = (calendar.component(.weekday, from: date) - calendar.component(.day, from: date) % 7 + 7) % 7
            let days = calendar.range(of: .day, in: .month, for: date)?.count ?? 0
            let events = Set(items.compactMap { Int($0.label.suffix(2)) })
            Text(date.formatted(.dateTime.month(.wide).year())).dockFont(.rowTitle, weight: .semibold)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(calendar.shortWeekdaySymbols, id: \.self) { name in
                    Text(name).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
                ForEach(0..<(offset + days), id: \.self) { slot in
                    let day = slot - offset + 1
                    Text(day > 0 ? String(day) : "").monospacedDigit().frame(width: 28, height: 28)
                        .fontWeight(events.contains(day) ? .bold : .regular)
                        .background(Circle().fill(events.contains(day) ? Color.dockAccent.opacity(0.2) : .clear))
                }
            }.accessibilityHidden(true)
            Divider()
            ForEach(items.sorted { $0.label < $1.label }) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.label.suffix(2)).monospacedDigit().fontWeight(.semibold)
                    Text(item.value).foregroundStyle(Color.dockSecondaryText)
                }
            }
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            DockChipFlow {
                ForEach(items) { item in
                    HStack(spacing: DockSpacing.tight) {
                        if style == .breadcrumb && item.id != items.first?.id {
                            Text("/").foregroundStyle(Color.dockSecondaryText)
                        }
                        Button(item.label) { selection = item.id }.buttonStyle(.dockLink)
                            .fontWeight(current?.id == item.id ? .bold : .regular)
                            .accessibilityAddTraits(current?.id == item.id ? .isSelected : [])
                    }
                }
            }
            if style == .tabs { Divider() }
            if let current { Text(current.value).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var quiz: some View {
        RichProgress(completed: checked.count, count: items.count)
        if let item = items.first(where: { !checked.contains($0.id) }) {
            Text(item.label).dockFont(.rowTitle, weight: .semibold)
            TextField("Your answer", text: $answer).textFieldStyle(.dockGlass)
                .onSubmit { check(item) }
            HStack {
                Button("Check") { check(item) }.disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Reveal") { feedback = item.value }
                Button("Skip") {
                    checked.insert(item.id)
                    answer = ""
                    feedback = ""
                }
            }.buttonStyle(.dockSecondary)
            if !feedback.isEmpty { Text(feedback).foregroundStyle(Color.dockSecondaryText) }
        } else {
            restart
        }
    }

    private func check(_ item: Item) {
        let expected = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(expected)
            == .orderedSame
        {
            checked.insert(item.id)
            answer = ""
            feedback = "Correct"
        } else {
            feedback = "Try again"
        }
    }

    @ViewBuilder private var matching: some View {
        if checked.count == items.count {
            restart
        } else {
            Text("Choose a term, then its match").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            HStack(alignment: .top, spacing: DockSpacing.group) {
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    ForEach(items) { item in
                        Button(item.label) {
                            selection = item.id
                            feedback = ""
                        }
                        .buttonStyle(.dockSecondary).disabled(checked.contains(item.id))
                        .accessibilityAddTraits(selection == item.id ? .isSelected : [])
                    }
                }
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    ForEach(items.dropFirst() + items.prefix(1)) { item in
                        Button {
                            if selection == nil {
                                feedback = "Select a term first"
                            } else if selection == item.id {
                                checked.insert(item.id)
                                selection = nil
                                feedback = "Matched"
                            } else {
                                feedback = "Try another match"
                            }
                        } label: {
                            Text(item.value).fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.dockLink).disabled(checked.contains(item.id))
                    }
                }
            }
            if let selection, let item = items.first(where: { $0.id == selection }) { Text("Selected: " + item.label) }
            if !feedback.isEmpty { Text(feedback) }
        }
    }

    private var restart: some View {
        HStack {
            Text("Session complete").fontWeight(.semibold)
            Spacer()
            Button("Start over") { reset() }.buttonStyle(.dockSecondary)
        }
    }

    private var ingredients: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            Text("\(checked.count) of \(items.count) ready").dockFont(.metadata).foregroundStyle(
                Color.dockSecondaryText)
            ForEach(items) { item in
                HStack {
                    Toggle(
                        item.label,
                        isOn: Binding(
                            get: { checked.contains(item.id) },
                            set: { on in
                                if on { checked.insert(item.id) } else { checked.remove(item.id) }
                            })
                    ).toggleStyle(.dockCheckbox)
                    Spacer()
                    Text(item.value).monospacedDigit().fontWeight(.medium)
                }
            }
        }
    }

    private var reading: some View {
        ForEach(items) { item in
            switch style {
            case .quote:
                HStack(alignment: .top, spacing: DockSpacing.group) {
                    Text("“").dockFont(.metric, weight: .bold).foregroundStyle(Color.dockAccent)
                    VStack(alignment: .leading, spacing: DockSpacing.tight) {
                        Text(item.value).dockFont(.conversation).italic()
                        Text("— " + item.label).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                }.textSelection(.enabled)
            case .chat:
                let first = item.label == items.first?.label
                entry(item).dockPadding(DockSpacing.group)
                    .background(
                        DockThemeShape(cornerRadius: 12, role: .control).fill(
                            first ? Color.dockBorderLight : Color.dockAccent.opacity(0.12))
                    )
                    .dockPadding(first ? .trailing : .leading, 32)
                    .frame(maxWidth: .infinity, alignment: first ? .leading : .trailing)
            case .contacts:
                HStack(spacing: DockSpacing.group) {
                    Text(
                        item.label.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
                            .uppercased()
                    )
                    .dockFont(.metadata, weight: .semibold).frame(width: 34, height: 34)
                    .background(Circle().fill(Color.dockAccent.opacity(0.14))).accessibilityHidden(true)
                    entry(item)
                }
            default:
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: DockSpacing.section) {
                        Text(item.label).frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.value).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minWidth: 390).textSelection(.enabled)
                    entry(item)
                }
                if item.id != items.last?.id { Divider() }
            }
        }
    }

    private var arguments: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 2)) {
            ForEach(["Pro", "Con"], id: \.self) { key in
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    Text(key == "Pro" ? "+  Pros" : "−  Cons").fontWeight(.semibold)
                        .foregroundStyle(key == "Pro" ? Color.dockSuccess : Color.dockWarning)
                    ForEach(items.filter { $0.label == key }) { item in Text(item.value).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var organization: some View {
        VStack(spacing: 0) {
            if let lead = items.first { entry(lead).dockPadding(DockSpacing.group).dockWell(.sunken) }
            Rectangle().fill(Color.dockBorder).frame(width: 1, height: 16)
            Divider()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: min(3, items.count - 1)))
            {
                ForEach(items.dropFirst()) { item in
                    VStack(spacing: DockSpacing.tight) {
                        Rectangle().fill(Color.dockBorder).frame(width: 1, height: 12)
                        entry(item)
                    }
                }
            }
        }
    }

    private var releases: some View {
        ForEach(labels, id: \.self) { label in
            let changes = items.filter { $0.label == label }
            HStack(alignment: .top, spacing: DockSpacing.group) {
                let icon =
                    switch label {
                    case "Added": "plus.circle"
                    case "Removed": "minus.circle"
                    case "Fixed": "wrench.adjustable"
                    default: "arrow.triangle.2.circlepath"
                    }
                Image(systemName: icon).frame(width: 18)
                    .foregroundStyle(label == "Removed" ? Color.dockDestructive : Color.dockAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    Text(label).fontWeight(.semibold)
                    ForEach(changes) { item in
                        Text(item.value).foregroundStyle(Color.dockSecondaryText).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var lanes: some View {
        ViewThatFits(in: .horizontal) {
            laneGrid.fixedSize(horizontal: true, vertical: true)
            VStack(alignment: .leading, spacing: DockSpacing.group) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(i + 1)").monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                        entry(item)
                    }
                }
            }
        }
    }

    private var laneGrid: some View {
        Group {
            Grid(alignment: .leading, horizontalSpacing: DockSpacing.control, verticalSpacing: DockSpacing.control) {
                ForEach(labels, id: \.self) { label in
                    GridRow {
                        Text(label).dockFont(.metadata, weight: .semibold)
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            if item.label == label {
                                Text("\(i + 1) · " + item.value).frame(idealWidth: 96, maxWidth: 165)
                                    .fixedSize(horizontal: false, vertical: true).dockPadding(DockSpacing.control)
                                    .dockWell(.sunken)
                            } else {
                                Rectangle().fill(Color.dockBorderLight).frame(height: 1).gridCellUnsizedAxes(
                                    .horizontal)
                            }
                        }
                    }
                }
            }.dockPadding(.bottom, DockSpacing.control)
        }
    }
}
