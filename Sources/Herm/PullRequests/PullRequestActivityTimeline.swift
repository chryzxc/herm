import SwiftUI

/// One column per loaded event, not a duration scale. The inspector and full feed share the same records.
struct PullRequestActivityTimeline: View {
    let items: [GitHubConversationItem]
    @Binding var selection: String?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragging = false

    nonisolated static func position(in items: [GitHubConversationItem], selection: String?) -> Int? {
        guard items.count > 1, let selection else { return nil }
        return items.firstIndex { $0.id == selection }
    }

    nonisolated static func destination(from index: Int?, delta: Int, count: Int) -> Int? {
        guard count > 1 else { return nil }
        let next = (index ?? (delta > 0 ? -1 : count)) + delta
        return (0..<count).contains(next) ? next : nil
    }

    private enum Lane: String, CaseIterable {
        case lifecycle = "Pull request"
        case commits = "Commits"
        case reviews = "Reviews"
        case comments = "Comments"

        static func track(for item: GitHubConversationItem) -> Self {
            switch item.activity {
            case .lifecycle: .lifecycle
            case .commit: .commits
            case .review, .reviewRequest: .reviews
            case .discussion: .comments
            }
        }
    }

    var body: some View {
        let index = Self.position(in: items, selection: selection)
        if items.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geometry in
                    let gutter: CGFloat = geometry.size.width < 360 ? 78 : 96
                    let width = max(1, geometry.size.width - gutter)
                    let page = ConversationPlayhead.page(
                        position: index ?? items.count - 1, count: items.count, columns: max(2, Int(width / 62)))
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Lane.allCases, id: \.self) { lane in
                                Text(lane.rawValue).lineLimit(1).frame(height: 27)
                            }
                        }
                        .frame(width: gutter, alignment: .leading).padding(.top, 22)
                        plot(page, width: width, index: index)
                    }
                }
                .frame(height: 130)
                HStack(spacing: 8) {
                    if let index {
                        Text("\(index + 1) of \(items.count)").monospacedDigit()
                        Button("Show all") { selection = nil }.buttonStyle(.dockLink)
                    } else {
                        Text("Select an event to inspect")
                    }
                    Spacer(minLength: 0)
                    DockToolGroup {
                        DockIconButton(
                            icon: .caretLeft, label: index == nil ? "Last event" : "Previous event", size: 24
                        ) {
                            step(-1, from: index)
                        }.disabled(index == 0)
                        DockIconButton(
                            icon: .caretRight, label: index == nil ? "First event" : "Next event", size: 24
                        ) {
                            step(1, from: index)
                        }.disabled(index == items.count - 1)
                    }
                }
            }
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private func plot(_ page: Range<Int>, width: CGFloat, index: Int?) -> some View {
        let stride = width / CGFloat(page.count)
        return HStack(spacing: 0) {
            ForEach(page, id: \.self) { offset in
                let item = items[offset]
                VStack(spacing: 0) {
                    Text(tick(offset, first: page.lowerBound)).monospacedDigit().lineLimit(1).frame(height: 22)
                    ForEach(Lane.allCases, id: \.self) { lane in
                        HStack(spacing: 0) {
                            Color.dockBorder.frame(height: 1)
                            if lane == Lane.track(for: item) {
                                mark(item).frame(width: 24)
                            }
                            Color.dockBorder.frame(height: 1)
                        }.frame(height: 27)
                    }
                }
                .frame(width: stride).contentShape(Rectangle())
                .background(index == offset ? Color.dockAccentMuted : Color.clear)
                .help(description(offset))
            }
        }
        .overlay(alignment: .leading) {
            if let index {
                Color.dockAccent.frame(width: focused ? 3 : 2)
                    .offset(x: CGFloat(index - page.lowerBound) * stride)
                    .animation(reduceMotion || dragging ? nil : .easeOut(duration: 0.13), value: index)
            }
        }
        .overlay(alignment: .bottom) {
            if focused { Color.dockAccent.frame(height: 2) }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    focused = true
                    selection = items[ConversationPlayhead.index(x: value.location.x, width: width, range: page)].id
                }
        )
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.leftArrow) {
            step(-1, from: index)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            step(1, from: index)
            return .handled
        }
        .onKeyPress(.escape) {
            guard index != nil else { return .ignored }
            selection = nil
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pull request activity timeline")
        .accessibilityValue(index.map(description) ?? "All \(items.count) events")
        .accessibilityAdjustableAction { direction in step(direction == .increment ? 1 : -1, from: index) }
    }

    @ViewBuilder private func mark(_ item: GitHubConversationItem) -> some View {
        switch item.activity {
        case .lifecycle:
            if let status = item.status {
                DockStatusIcon(state: status, size: 17)
            } else {
                DockIcon(.clock, size: 16)
            }
        case .commit: DockIcon(.gitCommit, size: 18, color: .dockInfo)
        case .review("APPROVED"): DockStatusIcon(state: .complete, size: 17)
        case .review("CHANGES_REQUESTED"): DockIcon(.pencilSimple, size: 17, color: .dockWarning)
        case .review: DockIcon(.chatText, size: 17, color: .dockReview)
        case .reviewRequest:
            if item.status == .review {
                DockStatusIcon(state: .review, size: 17)
            } else {
                DockIcon(.eyeSlash, size: 17)
            }
        case .discussion: DockIcon(.chatCircle, size: 16)
        }
    }

    private func tick(_ index: Int, first: Int) -> String {
        guard let date = items[index].date else { return "—" }
        if index > first, let previous = items[index - 1].date, Calendar.current.isDate(date, inSameDayAs: previous) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func description(_ index: Int) -> String {
        let item = items[index]
        return "\(index + 1) of \(items.count), \(Lane.track(for: item).rawValue), "
            + "\(item.author), \(item.summary), \(item.timestamp)"
    }

    private func step(_ delta: Int, from index: Int?) {
        if let next = Self.destination(from: index, delta: delta, count: items.count) {
            selection = items[next].id
        }
    }
}
