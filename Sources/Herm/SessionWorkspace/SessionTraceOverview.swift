import SwiftUI

/// Three time-space routes, cached with the projection rather than rebuilt on clock ticks.
struct SessionTraceOverviewGeometry: Sendable {
    enum Route: Int, CaseIterable, Sendable {
        case requests, workers, actions

        static let height: CGFloat = 14
        var y: CGFloat { (CGFloat(rawValue) + 0.5) * Self.height }

        var title: String {
            switch self {
            case .requests: "Requests"
            case .workers: "Workers"
            case .actions: "Actions"
            }
        }

        var tint: Color {
            switch self {
            case .requests: .dockSecondaryText
            case .workers: DockAccentColor.violet.fill
            case .actions: DockAccentColor.teal.fill
            }
        }

        init(_ kind: SessionTraceRow.Kind) {
            switch kind {
            case .turn: self = .requests
            case .agent: self = .workers
            default: self = .actions
            }
        }
    }

    struct RouteMarks: Sendable {
        var spans = Path()
        var moments = Path()
    }

    let marks: [Route: RouteMarks]
    let failures: Path
    let live: [SessionTraceRow]

    init(rows: [SessionTraceRow], origin: Date) {
        var marks: [Route: RouteMarks] = [:]
        var failures = Path()
        var live: [SessionTraceRow] = []
        for row in rows {
            guard let start = row.start, row.timing != .unavailable else { continue }
            if row.active {
                live.append(row)
                continue
            }
            let x = start.timeIntervalSince(origin)
            let route = Route(row.kind)
            let duration = row.elapsed(at: origin) ?? 0
            if duration > 0 {
                marks[route, default: RouteMarks()].spans.move(to: CGPoint(x: x, y: route.y))
                marks[route, default: RouteMarks()].spans.addLine(to: CGPoint(x: x + duration, y: route.y))
            } else {
                marks[route, default: RouteMarks()].moments.move(to: CGPoint(x: x, y: route.y - 2))
                marks[route, default: RouteMarks()].moments.addLine(to: CGPoint(x: x, y: route.y + 2))
            }
            if row.failed {
                let failureX = row.finish(at: origin)?.timeIntervalSince(origin) ?? x
                failures.move(to: CGPoint(x: failureX, y: route.y - 4))
                failures.addLine(to: CGPoint(x: failureX, y: route.y + 4))
            }
        }
        self.marks = marks
        self.failures = failures
        self.live = live
    }

    static func position(at x: CGFloat, width: CGFloat, span: Double) -> Double {
        min(1, max(0, x / max(1, width))) * span
    }
}

struct SessionTraceOverview: View {
    private typealias Route = SessionTraceOverviewGeometry.Route

    let spans: SessionTraceOverviewGeometry
    let origin: Date
    let now: Date
    let span: Double
    let scale: CGFloat
    let plotWidth: CGFloat
    let playhead: CGFloat?
    @ObservedObject var scroll: SessionTraceScroll
    let navigate: (Double) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Route.allCases, id: \.self) { route in
                    Text(route.title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        .frame(height: Route.height)
                }
            }
            VStack(spacing: 5) {
                GeometryReader { geometry in
                    diagram
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                navigate(
                                    SessionTraceOverviewGeometry.position(
                                        at: value.location.x, width: geometry.size.width, span: span))
                            }
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Run flow. Requests, workers and actions")
                        .accessibilityValue(SessionTraceCanvas.tickLabel(scroll.x / scale))
                        .accessibilityAdjustableAction { direction in
                            let center = Double((scroll.x + plotWidth / 2) / scale)
                            switch direction {
                            case .increment: navigate(min(span, center + span / 10))
                            case .decrement: navigate(max(0, center - span / 10))
                            @unknown default: break
                            }
                        }
                        .help("Drag to move the visible range. Tall ticks mark recorded failures.")
                }
                .frame(height: Route.height * CGFloat(Route.allCases.count))
                HStack {
                    Text("Start")
                    Spacer()
                    Text(SessionTraceCanvas.tickLabel(span)).monospacedDigit()
                }
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
            }
        }
    }

    private var diagram: some View {
        Canvas { context, size in
            let inset: CGFloat = 5
            let width = max(1, size.width - inset * 2)
            let factor = width / max(1, span)
            let transform = CGAffineTransform(a: factor, b: 0, c: 0, d: 1, tx: inset, ty: 0)
            let visibleWidth = min(width, max(3, plotWidth / scale * factor))
            if visibleWidth < width - 1 {
                let x = inset + min(width - visibleWidth, max(0, scroll.x / scale * factor))
                let rect = CGRect(x: x, y: 1, width: visibleWidth, height: size.height - 2)
                let viewport = Path(roundedRect: rect, cornerRadius: 4)
                context.fill(viewport, with: .color(.dockPrimaryText.opacity(0.06)))
                context.stroke(viewport, with: .color(.dockBorder))
            }
            for route in Route.allCases {
                let rail = CGRect(x: inset, y: route.y - 0.5, width: width, height: 1)
                context.fill(Path(rail), with: .color(.dockBorderLight))
                if let marks = spans.marks[route] {
                    for path in [marks.spans, marks.moments] {
                        context.stroke(
                            path.applying(transform), with: .color(route.tint),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                }
            }
            for row in spans.live {
                guard let start = row.start else { continue }
                let x = inset + start.timeIntervalSince(origin) * factor
                let end = min(size.width - inset, x + max(2, (row.elapsed(at: now) ?? 0) * factor))
                let y = Route(row.kind).y
                let path = Path { path in
                    path.move(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: end, y: y))
                }
                context.stroke(path, with: .color(.dockInfo), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                context.fill(
                    Path(ellipseIn: CGRect(x: end - 2.5, y: y - 2.5, width: 5, height: 5)),
                    with: .color(.dockInfo))
            }
            context.stroke(spans.failures.applying(transform), with: .color(.dockDestructive), lineWidth: 2)
            if let playhead {
                let x = inset + min(width, max(0, playhead / scale * factor))
                context.fill(
                    Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                    with: .color(.dockPrimaryText.opacity(0.6)))
            }
        }
    }
}
