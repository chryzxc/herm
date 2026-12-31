import SwiftUI

struct SessionWorkerFileView: View {
    private typealias Map = SessionWorkerFileMap
    let reports: [HermesSubagent]
    let revision: UInt64?
    let preferredWorker: String?
    let botMode: BotModeModel?
    let open: (String) -> Void
    @State private var map: Map?
    @State private var anchor: Map.Link?
    @State private var selection: Map.Node?
    @State private var detailPage = 0

    var body: some View {
        Group {
            if let map, map.pages.isEmpty {
                DockEmptyState(
                    title: "No reported files", detail: "Hermes has not reported file access for these workers.",
                    icon: .files
                )
                .dockPadding(DockSpacing.inspectorInset)
            } else if let map {
                if let botMode {
                    DockObservedPane(model: botMode) { roster in
                        content(map, bots: roster.botsByID, avatars: roster.avatarImages)
                    }
                } else {
                    content(map)
                }
            } else {
                DockLoadingState(title: "Preparing file map…").dockPadding(DockSpacing.inspectorInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: preferredWorker) { _, _ in
            anchor = nil
            selection = nil
            detailPage = 0
        }
        .task(id: revision) {
            guard revision != nil else { return }
            let input = reports
            let previous = map
            let work = Task.detached(priority: .userInitiated) { () throws -> SessionWorkerFileMap? in
                guard previous?.matches(input) != true else { return nil }
                return try SessionWorkerFileMap(input)
            }
            let value = await withTaskCancellationHandler {
                try? await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let value else { return }
            map = value
        }
    }

    private func content(_ map: Map, bots: [String: BotSummary] = [:], avatars: [String: Data] = [:]) -> some View {
        let index = map.pageIndex(for: anchor, preferredWorker: preferredWorker)
        let page = map.pages[index]
        let focus = selectedNode(page)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Files by worker").dockFont(.body, weight: .semibold)
                    Spacer()
                    if map.pages.count > 1 {
                        DockToolGroup {
                            pageButton(-1, index: index, map: map)
                            Text("\(index + 1) / \(map.pages.count)").dockFont(.metadata).monospacedDigit()
                            pageButton(1, index: index, map: map)
                        }
                    }
                }
                if map.truncated {
                    Text("Partial map · first \(Map.reportLimit) file reports")
                        .dockFont(.metadata).foregroundStyle(Color.dockWarning)
                }
                HStack(spacing: 14) {
                    legend("Wrote", dashed: false)
                    legend("Read only", dashed: true)
                }
                GeometryReader { bounds in
                    let width = bounds.size.width
                    HStack(spacing: 0) {
                        column(page.workers) { id in
                            if let worker = map.workers[id] {
                                let bot = worker.profileID.flatMap { bots[$0] }
                                let title = name(id, map: map, bots: bots)
                                let count = map.links[.worker(id)]?.count ?? 0
                                let subtitle = count == 1 ? "1 file" : "\(count) files"
                                node(.worker(id), title: title, subtitle: subtitle, focus: focus, page: page) {
                                    SubagentAvatar(
                                        worker: worker, bot: bot, imageData: bot.flatMap { avatars[$0.id] },
                                        state: .unknown, size: 24, showsStatus: false)
                                }
                            }
                        }
                        connectors(page, map: map, focus: focus)
                            .frame(width: max(40, min(200, width - 310, width * 0.28)))
                        column(page.paths) { path in
                            let count = map.writers[path] ?? 0
                            let subtitle = count == 0 ? "Read only" : (count == 1 ? "1 writer" : "\(count) writers")
                            node(.file(path), title: path, subtitle: subtitle, focus: focus, page: page) {
                                if width >= 360 {
                                    DockIcon(.fileText, size: 15, color: count > 1 ? .dockWarning : .dockSecondaryText)
                                }
                            }
                        }
                    }
                }
                .frame(height: CGFloat(max(page.workers.count, page.paths.count)) * 66)
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                detail(focus, map: map, bots: bots)
            }
            .dockPadding(DockSpacing.inspectorInset)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func selectedNode(_ page: Map.Page) -> Map.Node {
        switch selection {
        case .worker(let id) where page.workers.contains(id): return .worker(id)
        case .file(let path) where page.paths.contains(path): return .file(path)
        default:
            if anchor == nil, let preferredWorker, page.workers.contains(preferredWorker) {
                return .worker(preferredWorker)
            }
            return .file(page.paths[0])
        }
    }

    private func pageButton(_ step: Int, index: Int, map: Map) -> some View {
        let target = index + step
        return DockIconButton(
            icon: step < 0 ? .caretLeft : .caretRight, label: step < 0 ? "Previous files" : "Next files", size: 24
        ) {
            guard map.pages.indices.contains(target) else { return }
            anchor = map.pages[target].links.first
            selection = nil
            detailPage = 0
        }
        .disabled(!map.pages.indices.contains(target))
    }

    private func legend(_ name: String, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 2))
                p.addLine(to: CGPoint(x: 22, y: 2))
            }
            .stroke(Color.dockSecondaryText, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
            .frame(width: 22, height: 4)
            Text(name).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private func column<Content: View>(_ keys: [String], @ViewBuilder row: @escaping (String) -> Content) -> some View {
        VStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                row(key).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func node<Icon: View>(
        _ key: Map.Node, title: String, subtitle: String, focus: Map.Node, page: Map.Page,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let selected = key == focus
        return Button {
            selection = key
            anchor = page.links.first { key == .worker($0.worker) || key == .file($0.path) }
            detailPage = 0
        } label: {
            HStack(spacing: 6) {
                icon().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).dockFont(.body, weight: .semibold).lineLimit(1)
                        .truncationMode(title.contains("/") ? .head : .middle)
                    Text(verbatim: subtitle).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .dockCard(padding: 8, isActive: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title + " · " + subtitle)
    }

    private func connectors(_ page: Map.Page, map: Map, focus: Map.Node) -> some View {
        Canvas { context, size in
            for link in page.links {
                guard let lhs = page.workers.firstIndex(of: link.worker), let rhs = page.paths.firstIndex(of: link.path)
                else { continue }
                let start = size.height * (CGFloat(lhs) + 0.5) / CGFloat(page.workers.count)
                let end = size.height * (CGFloat(rhs) + 0.5) / CGFloat(page.paths.count)
                let active = focus == .worker(link.worker) || focus == .file(link.path)
                let tint = DockAccentColor.identity(for: link.worker).fill
                let mid = size.width / 2
                var path = Path()
                path.move(to: CGPoint(x: 0, y: start))
                path.addCurve(
                    to: CGPoint(x: size.width, y: end), control1: CGPoint(x: mid, y: start),
                    control2: CGPoint(x: mid, y: end))
                context.opacity = active ? 1 : 0.28
                context.stroke(
                    path, with: .color(tint),
                    style: StrokeStyle(lineWidth: active ? 2.5 : 1.5, dash: map.access[link] == .read ? [4, 3] : []))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func detail(_ node: Map.Node, map: Map, bots: [String: BotSummary]) -> some View {
        let links = map.links[node] ?? []
        let limit = 12
        let last = max(0, (links.count - 1) / limit)
        let current = min(detailPage, last)
        let start = current * limit
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                switch node {
                case .file(let path):
                    Text(verbatim: path).textSelection(.enabled)
                case .worker(let id):
                    Text(verbatim: name(id, map: map, bots: bots))
                    Spacer()
                    Button("Open worker") { open(id) }.buttonStyle(.dockLink)
                }
            }
            .dockFont(.body, weight: .semibold)
            .dockPadding(.bottom, 6)
            if last > 0 {
                HStack {
                    Text("\(start + 1)–\(min(start + limit, links.count)) of \(links.count)").dockFont(.metadata)
                    Spacer()
                    DockToolGroup {
                        DockIconButton(icon: .caretLeft, label: "Previous connections", size: 24) {
                            detailPage = max(0, current - 1)
                        }.disabled(current == 0)
                        DockIconButton(icon: .caretRight, label: "Next connections", size: 24) {
                            detailPage = min(last, current + 1)
                        }.disabled(current == last)
                    }
                }
            }
            ForEach(links.dropFirst(start).prefix(limit), id: \.self) { link in
                let target: Map.Node = node == .file(link.path) ? .worker(link.worker) : .file(link.path)
                let title = node == .file(link.path) ? name(link.worker, map: map, bots: bots) : link.path
                Button {
                    selection = target
                    anchor = link
                    detailPage = 0
                } label: {
                    HStack {
                        Text(verbatim: title).dockFont(.body).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(map.access[link]?.rawValue ?? "").dockFont(.metadata).foregroundStyle(
                            Color.dockSecondaryText)
                        DockIcon(.caretRight, size: 11, color: .dockSecondaryText)
                    }
                    .dockListRow()
                }
                .buttonStyle(.dockHover)
                .help(title)
            }
        }
    }

    private func name(_ id: String, map: Map, bots: [String: BotSummary]) -> String {
        guard let worker = map.workers[id] else { return id }
        return worker.profileID.flatMap { bots[$0]?.name } ?? map.titles[id] ?? id
    }
}
