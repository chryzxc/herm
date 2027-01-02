import Combine
import SwiftUI

/// Keep the lane subtree mounted across selection changes. Observe only the
/// inspector's detail publication, including quiet refreshes with the same ID.
struct KanbanTraceReader<Content: View>: View {
    let control: ControlCenterModel?
    let selection: String?
    let visible: [KanbanTaskSummary]
    @ViewBuilder let content: (KanbanBoardTrace?) -> Content

    @State private var links: Links?

    private struct Links: Equatable {
        let identity: KanbanTaskIdentity
        let parents: [String]
        let children: [String]

        init(_ detail: KanbanTaskDetail) {
            identity = KanbanTaskIdentity(boardSlug: detail.boardSlug, taskID: detail.id)
            parents = detail.parents
            children = detail.children
        }
    }

    var body: some View {
        let updates = control?.$kanbanDetail.map { $0.map(Links.init) }.eraseToAnyPublisher()
        let detail = control?.kanbanDetail
        let valid = links?.identity == control?.kanbanDetailTaskIdentity && links == detail.map(Links.init)
        VStack(spacing: 0) {
            content(valid ? KanbanBoardTrace(detail: detail, selection: selection, visible: visible) : nil)
        }
        .onReceive(updates ?? Just(nil).eraseToAnyPublisher()) { value in
            if links != value { links = value }
        }
    }
}

struct KanbanTraceBar: View {
    let trace: KanbanBoardTrace
    let open: (KanbanTaskSummary) -> Void

    var body: some View {
        HStack(spacing: 8) {
            links("Waits on", trace.parents, upstream: true)
            VStack(spacing: 2) {
                Text(verbatim: trace.current.title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                    .help(trace.current.title)
                    .accessibilityLabel("Selected task: \(trace.current.title)")
                if trace.hasHiddenLinks {
                    Text("More links in inspector")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .help("Some links are outside this view. See Dependencies in the inspector.")
                }
            }
            .frame(maxWidth: .infinity)
            links("Needed by", trace.children, upstream: false)
        }
    }

    @ViewBuilder private func links(_ title: String, _ tasks: [KanbanTaskSummary], upstream: Bool) -> some View {
        if !tasks.isEmpty {
            DockMenu(outlined: true) {
                ForEach(tasks) { task in
                    Button {
                        open(task)
                    } label: {
                        let lane = KanbanBoardPresentation.lane(for: task.status)
                        HStack(spacing: 6) {
                            DockStatusIcon(state: lane.statusIconState, size: 12, animates: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: task.title).lineLimit(2)
                                KanbanTenantPill(tenant: task.tenant)
                                Text(verbatim: "\(lane.rawValue) · \(task.id)")
                                    .dockFont(.metadata).lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: 280, alignment: .leading)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    KanbanTraceLine(upstream: upstream).frame(width: 20, height: 12)
                    Text("\(title) \(tasks.count)")
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                }
            }
            .fixedSize()
            .accessibilityLabel("\(title) \(tasks.count) in this view")
            .accessibilityHint("Choose a linked task to open it on the board")
        }
    }
}

struct KanbanTraceAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// Route outside the card faces, using the two tracks above the lane headers.
/// Anchors follow both scroll axes without publishing positions back to the board.
struct KanbanTraceWires: View {
    static let headerSpace: CGFloat = 24
    let trace: KanbanBoardTrace
    let anchors: [String: Anchor<CGRect>]

    var body: some View {
        GeometryReader { proxy in
            let frames = anchors.mapValues { proxy[$0] }.filter {
                $0.value.midY > Self.headerSpace + 37 && $0.value.midY < proxy.size.height
            }
            if let center = frames[trace.current.id] {
                KanbanTraceLine(
                    upstream: true, center: center, ends: frames.compactMap { trace.isParent($0.key) ? $0.value : nil })
                KanbanTraceLine(
                    upstream: false, center: center, ends: frames.compactMap { trace.isChild($0.key) ? $0.value : nil })
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct KanbanTraceLine: View {
    let upstream: Bool
    var center: CGRect?
    var ends: [CGRect] = []

    var body: some View {
        Canvas { context, size in
            let ink = GraphicsContext.Shading.color(upstream ? Color.dockPrimaryText : .dockSecondaryText)
            var path = Path()
            var marks = Path()
            func ports(from start: CGPoint, to end: CGPoint, sign: CGFloat) {
                marks.addEllipse(in: CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5))
                marks.move(to: end)
                marks.addLine(to: CGPoint(x: end.x - sign * 6, y: end.y - 4))
                marks.addLine(to: CGPoint(x: end.x - sign * 6, y: end.y + 4))
                marks.closeSubpath()
            }
            if let center {
                // Separate incoming and outgoing ports even for same-lane links.
                let side: CGFloat = upstream ? -1 : 1
                let y: CGFloat = upstream ? 6 : 16
                let root = CGPoint(x: upstream ? center.minX : center.maxX, y: center.midY)
                let x = root.x + side * 10
                for frame in ends {
                    let end = CGPoint(x: upstream ? frame.minX : frame.maxX, y: frame.midY)
                    let other = end.x + side * 10
                    path.move(to: root)
                    path.addLine(to: CGPoint(x: x, y: root.y))
                    if abs(x - other) > 1 {
                        path.addLine(to: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: other, y: y))
                    }
                    path.addLine(to: CGPoint(x: other, y: end.y))
                    path.addLine(to: end)
                    ports(from: upstream ? end : root, to: upstream ? root : end, sign: -side)
                }
            } else {
                let start = CGPoint(x: 2, y: size.height / 2)
                let end = CGPoint(x: size.width - 1, y: start.y)
                path.move(to: start)
                path.addLine(to: end)
                ports(from: start, to: end, sign: 1)
            }
            context.stroke(
                path, with: ink,
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: upstream ? [] : [4, 4]))
            context.fill(marks, with: ink)
        }
        .accessibilityHidden(true)
    }
}
