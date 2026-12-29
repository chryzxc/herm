import SwiftUI

struct RoadmapWindow {
    let dates: [Date]

    init(center: Date, count: Int, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: center)
        dates = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0 - count / 2, to: start) }
    }

    func day(at x: CGFloat, width: CGFloat) -> Date? {
        guard x >= 0, x < width else { return nil }
        let index = Int(x / width * CGFloat(dates.count))
        return dates.indices.contains(index) ? dates[index] : nil
    }
}

/// One set of dependency tracks follows the tasks when the schedule sorts them by day.
struct RoadmapTrace: View {
    let map: SpecMap
    @Binding var draft: RoadmapDraft
    let selected: SpecMapNode
    let timeline: Bool
    let select: (String) -> Void
    @State private var predecessor = ""
    @State private var center: Date?
    @State private var linkError: String?
    @GestureState private var linking: DragGesture.Value?
    @Namespace private var tracks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let rowHeight: CGFloat = 40

    var body: some View {
        let edges = draft.dependencies(in: map)
        let rows = timeline ? draft.scheduled(map) : map.ordered
        let incoming = Dictionary(grouping: edges, by: \.target)
        let proposals = Set(draft.links)
        GeometryReader { pane in
            let narrow = pane.size.width < 470
            let gutter: CGFloat = narrow ? 42 : 68
            let span = timeline ? pane.size.width * (narrow ? 0.4 : 0.5) : 0
            let date = center ?? draft.dates[selected.id] ?? draft.dates.values.min() ?? .now
            let window = RoadmapWindow(center: date, count: narrow ? 3 : 7)
            VStack(spacing: 0) {
                if timeline {
                    ruler(window.dates, width: span)
                } else {
                    HStack(spacing: 6) {
                        DockIcon(.flowArrow, size: 16, color: Color.dockSecondaryText)
                        Text(edges.isEmpty ? "Drag between ports to propose a dependency." : "Drag to link tasks")
                        Spacer(minLength: 0)
                        if !proposals.isEmpty { Text("┄ Proposed").foregroundStyle(Color.dockReview) }
                    }.foregroundStyle(Color.dockSecondaryText).frame(minHeight: 32)
                }
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { node in
                                let sources = incoming[node.id, default: []]
                                HStack(spacing: 0) {
                                    port(node, rows: rows, width: pane.size.width)
                                        .frame(width: gutter, alignment: .trailing)
                                    task(node, sources: sources, proposals: proposals)
                                    if timeline {
                                        RoadmapDays(node: node, window: window, date: draft.dates[node.id]) { day in
                                            select(node.id)
                                            draft.dates[node.id] = day
                                        }.frame(width: span)
                                    }
                                }
                                .frame(height: rowHeight)
                                .background(highlight(node, rows: rows))
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(Color.dockBorderLight).frame(height: 1).padding(.leading, gutter)
                                }
                                .id(node.id)
                            }
                        }
                        .coordinateSpace(name: tracks)
                        .background(alignment: .leading) {
                            wires(rows, edges: edges, proposals: proposals).frame(width: gutter - 12)
                        }
                        .background(alignment: .trailing) {
                            if timeline {
                                dateLinks(rows, edges: edges, proposals: proposals, days: window.dates)
                                    .frame(width: span)
                            }
                        }
                    }
                    .onChange(of: timeline, initial: true) { proxy.scrollTo(selected.id) }
                    .onChange(of: selected.id) { proxy.scrollTo(selected.id) }
                    .onChange(of: draft.dates[selected.id]) { proxy.scrollTo(selected.id) }
                    .onMoveCommand { direction in
                        guard let index = rows.firstIndex(where: { $0.id == selected.id }) else { return }
                        switch direction {
                        case .up where index > 0: select(rows[index - 1].id)
                        case .down where index + 1 < rows.count: select(rows[index + 1].id)
                        default: break
                        }
                    }
                }
            }
        }
        Divider()
        inspector(incoming[selected.id, default: []])
            .onChange(of: selected.id) {
                predecessor = ""
                linkError = nil
                center = nil
            }
            .onChange(of: timeline) {
                center = nil
                linkError = nil
            }
            .onChange(of: draft.dates[selected.id]) { center = nil }
            .onChange(of: predecessor) { linkError = nil }
            .onChange(of: draft.links) { linkError = nil }
        if let linkError { Text(linkError).foregroundStyle(Color.dockWarning) }
    }

    private func row(at point: CGPoint, in rows: [SpecMapNode]) -> SpecMapNode? {
        let index = Int(floor(point.y / rowHeight))
        return rows.indices.contains(index) ? rows[index] : nil
    }

    private func highlight(_ node: SpecMapNode, rows: [SpecMapNode]) -> some View {
        let target = linking.flatMap { row(at: $0.location, in: rows)?.id }
        return Color.dockAccent.opacity(target == node.id ? 0.22 : selected.id == node.id ? 0.1 : 0)
            .animation(DockMotion.animation(reduceMotion: reduceMotion), value: selected.id)
    }

    private func port(_ node: SpecMapNode, rows: [SpecMapNode], width: CGFloat) -> some View {
        Circle().strokeBorder(selected.id == node.id ? Color.dockAccent : Color.dockSecondaryText, lineWidth: 2)
            .frame(width: 10, height: 10)
            .background(Circle().fill(selected.id == node.id ? Color.dockAccent : Color.clear))
            .frame(width: 24, height: rowHeight).contentShape(Rectangle())
            .help("Drag from \(node.title) to a task that depends on it")
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(tracks))
                    .updating($linking) { value, state, _ in state = value }
                    .onEnded { value in
                        guard value.location.x >= 0, value.location.x <= width,
                            let target = row(at: value.location, in: rows)
                        else { return }
                        if draft.add(from: node.id, to: target.id, in: map) {
                            select(target.id)
                            predecessor = ""
                        } else {
                            linkError = draft.issue(from: node.id, to: target.id, in: map)
                        }
                    }
            ).accessibilityHidden(true)
    }

    private func wires(_ rows: [SpecMapNode], edges: [SpecMapEdge], proposals: Set<SpecMapEdge>) -> some View {
        let positions = Dictionary(rows.enumerated().map { ($1.id, (CGFloat($0) + 0.5) * rowHeight) }) { first, _ in
            first
        }
        return Canvas { context, size in
            let x = size.width - 5
            for edge in edges {
                guard let a = positions[edge.source], let b = positions[edge.target] else { continue }
                let bend = min(x, 10 + abs(b - a) * 0.26)
                let active = edge.source == selected.id || edge.target == selected.id
                let proposed = proposals.contains(edge)
                let color: Color = draft.reversed(edge) ? .dockWarning : proposed ? .dockReview : .dockSecondaryText
                var path = Path()
                path.move(to: CGPoint(x: x, y: a))
                path.addCurve(
                    to: CGPoint(x: x, y: b), control1: CGPoint(x: x - bend, y: a), control2: CGPoint(x: x - bend, y: b))
                context.stroke(
                    path, with: .color(color.opacity(active ? 1 : 0.55)),
                    style: StrokeStyle(lineWidth: active ? 2 : 1, dash: proposed ? [4, 3] : []))
                var arrow = Path()
                arrow.move(to: CGPoint(x: x - 6, y: b - 4))
                arrow.addLine(to: CGPoint(x: x, y: b))
                arrow.addLine(to: CGPoint(x: x - 6, y: b + 4))
                context.stroke(arrow, with: .color(color), lineWidth: 1.5)
            }
            if let linking {
                var path = Path()
                path.move(to: linking.startLocation)
                path.addLine(to: linking.location)
                context.stroke(path, with: .color(.dockAccent), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func task(_ node: SpecMapNode, sources: [SpecMapEdge], proposals: Set<SpecMapEdge>) -> some View {
        let warning = sources.contains(where: draft.reversed) || !node.unresolved.isEmpty
        let summary = sources.compactMap { edge -> String? in
            guard let task = map.node(edge.source) else { return nil }
            return (proposals.contains(edge) ? "Proposed: " : "") + task.title
        }.joined(separator: ", ")
        let missing = "Missing: " + node.unresolved.joined(separator: ", ")
        let detail = !node.unresolved.isEmpty ? missing : summary.isEmpty ? "No prerequisite" : "After \(summary)"
        let date = draft.dates[node.id]?.formatted(date: .abbreviated, time: .omitted) ?? "Unscheduled"
        return Button {
            select(node.id)
        } label: {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(node.title).fontWeight(node.id == selected.id ? .semibold : .medium)
                    Text(warning && node.unresolved.isEmpty ? "Before prerequisite · \(detail)" : detail)
                        .font(.system(size: 11)).foregroundStyle(warning ? Color.dockWarning : Color.dockSecondaryText)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !timeline { Text(date).foregroundStyle(Color.dockSecondaryText) }
            }.lineLimit(1).padding(.trailing, 6).frame(height: rowHeight).contentShape(Rectangle())
        }.buttonStyle(.dockHover).accessibilityAddTraits(selected.id == node.id ? .isSelected : [])
            .accessibilityValue(date).help("\(node.title) [\(node.id)]\n\(detail)\n\(date)")
    }

    private func dateLinks(_ rows: [SpecMapNode], edges: [SpecMapEdge], proposals: Set<SpecMapEdge>, days: [Date])
        -> some View
    {
        let indices = Dictionary(rows.enumerated().map { ($1.id, $0) }) { first, _ in first }
        let dates = draft.dates
        return Canvas { context, size in
            func point(_ id: String) -> CGPoint? {
                guard let date = dates[id], let row = indices[id],
                    let column = days.firstIndex(of: Calendar.current.startOfDay(for: date))
                else { return nil }
                return CGPoint(
                    x: (CGFloat(column) + 0.5) * size.width / CGFloat(days.count),
                    y: (CGFloat(row) + 0.5) * rowHeight)
            }
            for edge in edges where edge.source == selected.id || edge.target == selected.id {
                guard let from = point(edge.source), let to = point(edge.target) else { continue }
                let direction: CGFloat = from.y < to.y ? 1 : -1
                let proposed = proposals.contains(edge)
                let ink: Color = draft.reversed(edge) ? .dockWarning : proposed ? .dockReview : .dockAccent
                var path = Path()
                path.move(to: CGPoint(x: from.x, y: from.y + direction * 9))
                // Long links travel in a day boundary, never through an unrelated milestone.
                let side: CGFloat = to.x > from.x ? -1 : 1
                let track = to.x + side * size.width / CGFloat(days.count) / 2
                let inset = direction * rowHeight / 2
                path.addCurve(
                    to: CGPoint(x: track, y: from.y + inset),
                    control1: CGPoint(x: from.x, y: from.y + inset),
                    control2: CGPoint(x: track, y: from.y + inset - direction * 6))
                path.addLine(to: CGPoint(x: track, y: to.y - inset))
                path.addCurve(
                    to: CGPoint(x: to.x, y: to.y - direction * 9),
                    control1: CGPoint(x: track, y: to.y - inset + direction * 6),
                    control2: CGPoint(x: to.x, y: to.y - inset))
                context.stroke(
                    path, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, dash: proposed ? [4, 3] : []))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func ruler(_ days: [Date], width: CGFloat) -> some View {
        HStack(spacing: 0) {
            DockToolGroup {
                DockIconButton(icon: .caretLeft, label: "Previous days") {
                    if let first = days.first {
                        center = Calendar.current.date(byAdding: .day, value: -1 - days.count / 2, to: first)
                    }
                }
                DockIconButton(icon: .caretRight, label: "Next days") {
                    if let last = days.last {
                        center = Calendar.current.date(byAdding: .day, value: 1 + days.count / 2, to: last)
                    }
                }
            }
            if let first = days.first, let last = days.last {
                if Calendar.current.isDate(first, equalTo: last, toGranularity: .month) {
                    Text(first, format: .dateTime.month(.abbreviated).year()).lineLimit(1)
                } else {
                    Text("\(first, format: .dateTime.month())–\(last, format: .dateTime.month())").lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    VStack(spacing: 2) {
                        Text(day, format: .dateTime.weekday(.abbreviated)).font(.system(size: 11))
                        Text(day, format: .dateTime.day()).fontWeight(.medium)
                    }.frame(maxWidth: .infinity).help(day.formatted(date: .complete, time: .omitted))
                }
            }.frame(width: width)
        }.padding(.bottom, 4)
    }

    private func inspector(_ sources: [SpecMapEdge]) -> some View {
        let issue = draft.issue(from: predecessor, to: selected.id, in: map)
        return VStack(alignment: .leading, spacing: 6) {
            Text(selected.title).fontWeight(.semibold).textSelection(.enabled).lineLimit(2)
            if timeline {
                HStack {
                    if let date = draft.dates[selected.id] {
                        let picker = DatePicker(
                            "Proposed date",
                            selection: Binding(
                                get: { date }, set: { draft.dates[selected.id] = Calendar.current.startOfDay(for: $0) }),
                            displayedComponents: .date)
                        ViewThatFits(in: .horizontal) {
                            picker.fixedSize()
                            picker.labelsHidden()
                        }
                        Button("Clear date") { draft.dates[selected.id] = nil }
                    } else {
                        DockIcon(.calendarBlank, size: 20, color: Color.dockSecondaryText)
                        Button("Schedule for today") {
                            draft.dates[selected.id] = Calendar.current.startOfDay(for: .now)
                        }
                    }
                }
                Text("Click or drag across a row to propose a day.").foregroundStyle(Color.dockSecondaryText)
            } else {
                HStack(spacing: 6) {
                    Picker("Depends on", selection: $predecessor) {
                        Text("Choose prerequisite").tag("")
                        ForEach(map.ordered) { task in Text("\(task.title) [\(task.id)]").tag(task.id) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                    Button("Propose link") {
                        if draft.add(from: predecessor, to: selected.id, in: map) { predecessor = "" }
                    }.disabled(issue != nil)
                    DockIconButton(icon: .arrowCounterClockwise, label: "Undo last proposed link") {
                        draft.undoLink()
                    }.disabled(draft.links.isEmpty)
                }
                if let issue, !predecessor.isEmpty { Text(issue).foregroundStyle(Color.dockWarning) }
            }
            if !sources.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Text("Depends on").foregroundStyle(Color.dockSecondaryText)
                        ForEach(sources, id: \.self) { edge in
                            if let from = map.node(edge.source) {
                                Button((draft.links.contains(edge) ? "Proposed: " : "") + from.title) {
                                    select(from.id)
                                }.buttonStyle(.dockLink)
                                if draft.reversed(edge) { Text("Scheduled later").foregroundStyle(Color.dockWarning) }
                            }
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct RoadmapDays: View {
    let node: SpecMapNode
    let window: RoadmapWindow
    let date: Date?
    let schedule: (Date) -> Void
    @GestureState private var preview: Date?

    var body: some View {
        GeometryReader { pane in
            let days = window.dates
            let index = date.flatMap { date in days.firstIndex { Calendar.current.isDate($0, inSameDayAs: date) } }
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    ZStack {
                        if Calendar.current.isDateInWeekend(day) { Color.dockBorderLight.opacity(0.5) }
                        if preview == day || (preview == nil && index.map { days[$0] == day } == true) {
                            DockIcon(.diamond, size: 20, weight: .fill, color: Color.dockAccent)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .leading) { Rectangle().fill(Color.dockBorderLight).frame(width: 1) }
                        .help("Schedule \(node.title) for \(day.formatted(date: .complete, time: .omitted))")
                }
            }
            .overlay {
                if index == nil && preview == nil {
                    Text(date?.formatted(date: .abbreviated, time: .omitted) ?? "Unscheduled")
                        .font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($preview) { value, state, _ in state = day(at: value.location, size: pane.size) }
                    .onEnded { value in if let day = day(at: value.location, size: pane.size) { schedule(day) } }
            ).accessibilityHidden(true)
        }
    }

    private func day(at point: CGPoint, size: CGSize) -> Date? {
        guard CGRect(origin: .zero, size: size).contains(point) else { return nil }
        return window.day(at: point.x, width: size.width)
    }
}
