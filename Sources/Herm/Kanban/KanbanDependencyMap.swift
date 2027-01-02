import SwiftUI

/// A page in one direction of the open card's dependency graph. Slicing before
/// resolving titles keeps rendering and selection independent of link count.
struct KanbanDependencyPage {
    enum Direction: String {
        case parent = "Waits on"
        case current = "This task"
        case child = "Needed by"
    }

    struct Link: Hashable {
        let direction: Direction
        let id: String
    }

    static let limit = 2
    let direction: Direction
    let page: Int
    let lastPage: Int
    let links: [Link]

    init(_ direction: Direction, ids: [String], page: Int) {
        self.direction = direction
        lastPage = max(0, ids.count - 1) / Self.limit
        self.page = min(lastPage, max(0, page))
        let start = self.page * Self.limit
        var seen = Set<String>()
        links = ids.dropFirst(start).prefix(Self.limit).compactMap { id in
            seen.insert(id).inserted ? Link(direction: direction, id: id) : nil
        }
    }

    /// Even identical board slugs and task IDs on different gateways must not
    /// share resolved targets or accept each other's navigation actions.
    struct Scope: Equatable {
        private let owner: ObjectIdentifier
        private let binding: UInt64
        private let profile: String?
        private let revision: UInt64

        @MainActor init(_ control: ControlCenterModel) {
            owner = ObjectIdentifier(control)
            binding = control.clientBindingGeneration
            profile = control.projectProfileID
            revision = control.kanbanInventoryRevision
        }
    }

    /// One pass per source, off the main actor. Retain only the visible targets.
    struct Lookup: Equatable {
        let boardSlug: String?
        let scope: Scope
        let ids: [String]

        struct Target {
            let task: KanbanTaskSummary
            let inBoard: Bool
        }

        func resolve(board: [KanbanTaskSummary], aggregate: [KanbanTaskSummary]) -> [String: Target] {
            guard let boardSlug, !boardSlug.isEmpty else { return [:] }
            var remaining = Set(ids)
            var found: [String: Target] = [:]
            for (tasks, inBoard) in [(board, true), (aggregate, false)] {
                for task in tasks {
                    if remaining.isEmpty || Task.isCancelled { return found }
                    if task.boardSlug == boardSlug, remaining.remove(task.id) != nil {
                        found[task.id] = Target(task: task, inBoard: inBoard)
                    }
                }
            }
            return found
        }
    }

    struct Card {
        let link: Link
        let title: String
        let tenant: String?
        let status: String?
        private let eventNote: String?
        let result: String?
        let target: Lookup.Target?

        /// Scrub only the selected card's bounded preview. The Activity tab
        /// remains the place to read the full event history.
        var activity: String? {
            guard let eventNote else { return nil }
            let summary = HermesDiagnosticsService.safeSummary(String(eventNote.prefix(1_000)))
            return summary.isEmpty || summary == result ? nil : summary
        }

        init(current detail: KanbanTaskDetail) {
            link = Link(direction: .current, id: detail.id)
            title = detail.title
            tenant = detail.tenant
            status = detail.status
            eventNote = KanbanInspectorPresentation.readableEventNote(
                detail.events.last?.note, kind: detail.events.last?.kind)
            // The open task's result belongs with the run-bound handoff.
            result = nil
            target = nil
        }

        init(_ link: Link, detail: KanbanTaskDetail, targets: [String: Lookup.Target]) {
            self.link = link
            let related = detail.linkedTasks[link.id]
            let resolved = targets[link.id]
            title = related?.title ?? resolved?.task.title ?? link.id
            tenant = resolved?.task.tenant
            status = related?.status ?? resolved?.task.status
            eventNote = KanbanInspectorPresentation.readableEventNote(
                resolved?.task.latestEventNote, kind: resolved?.task.latestEventKind)
            result = link.direction == .child ? related?.result : nil
            target = resolved
        }
    }
}

struct KanbanDependencyMap: View {
    private typealias Page = KanbanDependencyPage
    let detail: KanbanTaskDetail
    let scope: KanbanDependencyPage.Scope
    let board: [KanbanTaskSummary]
    let aggregate: [KanbanTaskSummary]
    let open: (KanbanDependencyPage.Lookup.Target) -> Void

    @Environment(\.dockHostVisible) private var visible
    @Environment(\.dockWorkspaceScale) private var scale
    @State private var parentPage = 0
    @State private var childPage = 0
    @State private var selection: Page.Link?
    @State private var lookup: (key: Page.Lookup, targets: [String: Page.Lookup.Target])?

    var body: some View {
        let parents = Page(.parent, ids: detail.parents, page: parentPage)
        let children = Page(.child, ids: detail.children, page: childPage)
        let links = parents.links + children.links
        let key = Page.Lookup(boardSlug: detail.boardSlug, scope: scope, ids: links.map(\.id))
        let targets = lookup?.key == key ? lookup?.targets ?? [:] : [:]
        let cards = links.map { Page.Card($0, detail: detail, targets: targets) }
        let current = Page.Card(current: detail)
        let focus = selection == current.link ? current : cards.first { $0.link == selection } ?? cards.first ?? current
        let wide: CGFloat = (parents.links.isEmpty || children.links.isEmpty ? 334 : 512) * scale
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                graph(cards, current: current, focus: focus.link, horizontal: true)
                    .frame(minWidth: wide, idealWidth: wide, maxWidth: .infinity)
                graph(cards, current: current, focus: focus.link, horizontal: false)
            }
            if parents.lastPage > 0 || children.lastPage > 0 {
                DockChipFlow(spacing: 12) {
                    pager(parents, ids: detail.parents, index: $parentPage)
                    pager(children, ids: detail.children, index: $childPage)
                }
            }
            preview(focus).id(focus.link)
        }
        .task(id: visible ? key : nil) {
            guard visible, lookup?.key != key else { return }
            let work = Task.detached(priority: .userInitiated) { [board, aggregate] in
                key.resolve(board: board, aggregate: aggregate)
            }
            let results = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            lookup = (key, results)
        }
    }

    private func graph(_ cards: [Page.Card], current: Page.Card, focus: Page.Link, horizontal: Bool) -> some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            branch(cards.filter { $0.link.direction == .parent }, focus: focus, horizontal: horizontal)
            node(current, active: current.link == focus)
            branch(cards.filter { $0.link.direction == .child }, focus: focus, horizontal: horizontal)
        }
    }

    @ViewBuilder private func branch(_ cards: [Page.Card], focus: Page.Link, horizontal: Bool) -> some View {
        if let first = cards.first {
            let upstream = first.link.direction == .parent
            let reserveTenant = horizontal && cards.contains { $0.tenant != nil }
            let layout = horizontal ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                ForEach(cards, id: \.link) { card in
                    node(card, active: card.link == focus, reserveTenant: reserveTenant)
                }
            }
            .padding(horizontal ? (upstream ? .trailing : .leading) : (upstream ? .bottom : .top), 26)
            .background(
                alignment: horizontal ? (upstream ? .trailing : .leading) : (upstream ? .bottom : .top)
            ) {
                connections(cards, focus: focus, upstream: upstream, horizontal: horizontal)
                    .frame(width: horizontal ? 26 : nil, height: horizontal ? nil : 26)
            }
        }
    }

    private func connections(_ cards: [Page.Card], focus: Page.Link, upstream: Bool, horizontal: Bool) -> some View {
        Canvas { context, size in
            let cross = horizontal ? size.height : size.width
            let axis = horizontal ? size.width : size.height
            func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                horizontal ? CGPoint(x: along, y: across) : CGPoint(x: across, y: along)
            }
            // Two incoming paths meet at one arrowhead. Paint the active one last.
            for offset in cards.indices {
                let index = cards.first?.link == focus ? cards.count - 1 - offset : offset
                let endpoint = (CGFloat(index) + 0.5) * (cross + 8) / CGFloat(cards.count) - 4
                let start = upstream ? endpoint : cross / 2
                let end = upstream ? cross / 2 : endpoint
                var path = Path()
                path.move(to: point(0, start))
                path.addCurve(
                    to: point(axis, end), control1: point(axis * 0.6, start), control2: point(axis * 0.4, end))
                path.move(to: point(axis - 4, end - 3))
                path.addLine(to: point(axis, end))
                path.addLine(to: point(axis - 4, end + 3))
                let active = focus.direction == .current || focus == cards[index].link
                context.stroke(
                    path, with: .color(active ? .dockPrimaryText : .dockMetadataText), lineWidth: active ? 1.8 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func statusLabel(_ status: String?) -> String {
        status.map(KanbanInspectorPresentation.eventStatusTitle) ?? "Status unavailable"
    }

    private func node(_ card: Page.Card, active: Bool, reserveTenant: Bool = false) -> some View {
        let lane = card.status.flatMap(KanbanBoardPresentation.knownLane(for:))
        let name = card.title == card.link.id ? card.title : "\(card.title) · \(card.link.id)"
        return Button {
            selection = card.link
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(card.link.direction.rawValue).dockFont(.metadata).layoutPriority(1)
                    Spacer(minLength: 0)
                    if card.title != card.link.id {
                        Text(verbatim: card.link.id).dockFont(.metadata, design: .monospaced).truncationMode(.middle)
                    }
                }.foregroundStyle(Color.dockMetadataText)
                Text(verbatim: card.title).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
                // The connector canvas divides each vertical branch into equal slots.
                if reserveTenant && card.tenant == nil {
                    Text(" ").dockPill().hidden().accessibilityHidden(true)
                } else {
                    KanbanTenantPill(tenant: card.tenant)
                }
                HStack(spacing: 4) {
                    DockStatusIcon(state: lane?.statusIconState ?? .unknown, size: 12, animates: false)
                    Text(verbatim: statusLabel(card.status)).dockFont(.metadata).foregroundStyle(
                        lane?.color ?? .dockSecondaryText)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockCard(padding: 8, isActive: active, isSolid: true)
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel("\(card.link.direction.rawValue) \(name)")
        .accessibilityValue(
            [statusLabel(card.status), card.tenant.map { "Tenant: \($0)" }].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint("Show task preview below the map")
        .help("Inspect \(name)")
    }

    @ViewBuilder private func pager(_ page: Page, ids: [String], index: Binding<Int>) -> some View {
        if page.lastPage > 0 {
            HStack(spacing: 5) {
                Text(page.direction.rawValue).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                DockToolGroup {
                    DockIconButton(icon: .caretLeft, label: "Previous page · \(page.direction.rawValue)", size: 24) {
                        index.wrappedValue = page.page - 1
                        selection = Page(page.direction, ids: ids, page: page.page - 1).links.first
                    }.disabled(page.page == 0)
                    // Keep the next button under the pointer across digit boundaries.
                    let total = page.lastPage + 1
                    ZStack {
                        Text(verbatim: "\(total)/\(total)").hidden()
                        Text(verbatim: "\(page.page + 1)/\(total)")
                    }
                    .dockFont(.metadata).monospacedDigit().fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Page \(page.page + 1) of \(total)")
                    DockIconButton(icon: .caretRight, label: "Next page · \(page.direction.rawValue)", size: 24) {
                        index.wrappedValue = page.page + 1
                        selection = Page(page.direction, ids: ids, page: page.page + 1).links.first
                    }.disabled(page.page == page.lastPage)
                }
            }.fixedSize()
        }
    }

    private func preview(_ card: Page.Card) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider().overlay(Color.dockBorderLight)
            HStack(spacing: 6) {
                Text(verbatim: card.link.id).dockFont(.metadata, design: .monospaced).lineLimit(1)
                    .truncationMode(.middle).help(card.link.id)
                DockCopyButton(
                    card.link.id, accessibilityLabel: "Copy task ID · \(card.link.id)", presentation: .icon,
                    iconSize: 12
                )
                .buttonStyle(.dockHover)
                Spacer(minLength: 4)
                if let target = card.target {
                    Button("Open task", icon: .arrowRight) { open(target) }.buttonStyle(.dockLink)
                }
            }
            Text(verbatim: card.title).dockFont(.body, weight: .semibold).textSelection(.enabled)
            KanbanTenantPill(tenant: card.tenant)
            if let note = card.activity {
                Text(verbatim: note).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(3).textSelection(.enabled)
                    .accessibilityLabel("Latest board event, \(note)")
            }
            if let result = card.result, !result.isEmpty {
                DisclosureGroup("Latest result") {
                    Text(verbatim: result).textSelection(.enabled)
                }.dockFont(.metadata)
            }
        }
    }
}
