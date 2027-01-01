import Combine
import SwiftUI

@MainActor
struct AtlasLibrary {
    let gateway: String
    let profile: String?
    let sessions: [HermesSession]
    let projects: [String: String]
    let index: RichArtifactIndex.Snapshot
    let groups: [ArtifactRecord]

    init(
        model: DockModel, sessions: [ProfileScopedID: HermesSession], index: RichArtifactIndex.Snapshot,
        project: (HermesSession) -> String?
    ) {
        gateway = model.gatewaySettings.id
        let scope = model.profileScopeID
        profile = scope
        self.index = index
        self.sessions = sessions.values.filter { $0.profileID == scope && !$0.isHidden }
            .sorted { ($0.lastUpdatedAt ?? .distantPast) > ($1.lastUpdatedAt ?? .distantPast) }
        var paths: [String: String] = [:]
        for session in self.sessions { paths[session.id] = project(session) }
        projects = paths
        groups = index.latest.filter { record in
            record.profileID == scope && record.unavailableBookmark == nil
                && sessions[record.scopedSessionID]?.isHidden == false
        }
    }

    func matches(_ model: DockModel) -> Bool {
        model.profileScopeID == profile && model.gatewaySettings.id == gateway && !model.profileScopeUnavailable
    }
}

struct AtlasWorkspace: View {

    let model: DockModel
    let library: AtlasLibrary
    let open: ((HermesSession) -> Void)?
    @Environment(\.chatContextRouter) private var router
    @State var sources = AtlasSources()
    @State var page = AtlasPage.map
    @State private var camera: AtlasCamera?
    @State private var preview: ArtifactAtlas.Card?
    @State private var showInspector = true
    @State private var compactInspector = false
    @State var project = ""
    @State var criteria = ""
    @State var request = ""
    @State var review = AtlasReviewState()
    @State private var query = ""
    @State private var note = ""
    @State private var address = ""
    @State private var showSummary = false
    @State private var draft: ChatContext?
    @State private var scopeRevision = 0

    var board: ArtifactAtlas { sources.board }
    var selected: [ArtifactAtlas.Card] { board.selected }
    var chats: [HermesSession] {
        library.sessions.filter { project.isEmpty || library.projects[$0.id] == project }
    }

    var body: some View {
        VStack(spacing: 0) {
            AtlasHeader(
                page: $page, project: $project, projects: Set(library.projects.values).sorted(), count: selected.count,
                clear: { sources.board.selection = [] }, draft: { prepareDraft() })
            Divider()
            switch page {
            case .map, .research:
                workspace
            case .shelf:
                AtlasShelf(model: model, library: library, project: project, sources: $sources)
            case .compare:
                comparison
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Temporary board · Closing discards notes and pins")
                    Spacer()
                    Text("Solid: recorded   Dashed: manual")
                }
                Text("Closing discards notes and pins")
            }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).padding(8)
        }
        .onChange(of: board.selection) { review = AtlasReviewState() }
        .onChange(of: board.cards.isEmpty) { _, empty in
            if empty { camera = nil }
        }
        .onChange(of: page) { old, new in
            compactInspector = false
            if old == .shelf && new == .map { camera = nil }
        }
        .dockSheet(item: $preview) { card in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(card.title).font(.headline).lineLimit(2)
                    Spacer()
                    Button("Done") { preview = nil }.buttonStyle(.dockSecondary).keyboardShortcut(.cancelAction)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let output = sources.outputs[card.id] {
                            AtlasPreview(record: output, model: model).id(card.id).frame(minHeight: 260)
                        } else if !card.excerpt.isEmpty {
                            Text(card.excerpt).textSelection(.enabled)
                        }
                        if !card.reference.isEmpty {
                            Text(card.reference).textSelection(.enabled).foregroundStyle(Color.dockSecondaryText)
                        }
                        if let session = sources.sessions[sources.origins[card.id] ?? card.id]
                            ?? sources.sourceChats[card.id], let open
                        {
                            Button("Open source chat") {
                                preview = nil
                                open(session)
                            }.buttonStyle(.dockLink)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                AtlasAnnotation(board: $sources.board, card: card)
            }.padding(18).frame(width: 560, height: 500)
        }
        .dockSheet(item: $draft) { context in
            let _ = scopeRevision
            VStack(alignment: .leading, spacing: 12) {
                Text("New chat · \(library.profile ?? "Launch profile")").font(.headline)
                Text("Review the selected excerpts, citations and paths before attaching. Nothing is sent.")
                ScrollView {
                    Text(context.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Cancel") { draft = nil }.buttonStyle(.dockSecondary).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Attach to new draft") {
                        guard library.matches(model) else { return }
                        router?.attach(context, to: nil) { draft = nil }
                    }.buttonStyle(.dockPrimary).disabled(router == nil || !library.matches(model))
                }
            }.padding(20).frame(width: 560, height: 460)
                .onReceive(
                    Publishers.Merge(
                        DockModel.changed(model.$profileScopeID), DockModel.changed(model.$profileScopeUnavailable)
                    )
                ) { scopeRevision &+= 1 }
        }
    }

    func prepareDraft(revision: Bool = false) {
        let instructions = revision ? "Propose a revision. Do not publish.\n" + review.notes : ""
        let body = [
            instructions, request, criteria.isEmpty ? "" : "Criteria: \(criteria)",
            "Selected material (reference only):", board.context,
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        draft = ChatContext(
            id: "artifact-map:\(UUID())", title: revision ? "Revision request" : "Map selection", body: body)
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 720
            HStack(spacing: 0) {
                if page == .map {
                    AtlasCanvas(
                        board: $sources.board, camera: $camera, hasChats: !chats.isEmpty,
                        add: addRecent, shelf: { page = .shelf }, preview: { preview = board.card($0) },
                        thumbnail: { id in
                            if let record = sources.outputs[id] {
                                AtlasThumbnail(record: record, model: model)
                            }
                        })
                } else {
                    explorer
                }
                if !compact && showInspector {
                    Divider()
                    ScrollView { inspector.padding(12) }.frame(width: 284)
                }
            }
            .overlay(alignment: .topTrailing) {
                if compact || !showInspector {
                    DockFloatingToolbar {
                        DockIconButton(icon: .sidebarSimple, label: "Show inspector") {
                            if compact { compactInspector = true } else { showInspector = true }
                        }
                        .dockPopover(isPresented: $compactInspector) {
                            ScrollView { inspector.padding(12) }.frame(width: 284, height: 460).dockMenuSurface()
                        }
                    }.padding(8)
                }
            }
        }
    }

    private func addRecent() {
        for session in chats.prefix(24).reversed() { _ = sources.chat(session, gateway: library.gateway) }
        camera = nil
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Inspector").font(.system(size: 12, weight: .semibold))
                Spacer()
                DockIconButton(icon: .sidebarSimple, label: "Hide inspector") {
                    if compactInspector { compactInspector = false } else { showInspector = false }
                }
            }
            if let card = selected.last {
                AtlasSelection(board: $sources.board, card: card) {
                    compactInspector = false
                    preview = card
                }
                Divider()
            }
            if page == .map {
                Button("Add recent chats", action: addRecent).buttonStyle(.dockSecondary)
                    .disabled(chats.isEmpty).help("Place the 24 most recent chats")
                DockSearchField(placeholder: "Find a chat", text: $query, accessibilityDescription: "Search chats")
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(
                            chats.filter { query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query) }
                        ) { session in
                            Button("+ \(session.displayTitle)") {
                                let id = sources.chat(session, gateway: library.gateway)
                                focus(id)
                            }.buttonStyle(.dockLink).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 124)
                Divider()
            }
            TextField("Note, alternative name or cluster", text: $note, axis: .vertical).textFieldStyle(.dockGlass)
            TextField("Source URL or reference", text: $address).textFieldStyle(.dockGlass)
            HStack {
                DockMenu(outlined: true) {
                    ForEach([ArtifactAtlas.Kind.question, .finding, .source, .quote, .region], id: \.rawValue) { kind in
                        Button(kind.rawValue) { create(kind) }
                            .disabled(
                                kind == .region
                                    ? !selected.contains(where: { $0.kind != .region })
                                    : (kind == .source || kind == .quote) && address.isEmpty
                                        && (selected.first?.reference.isEmpty ?? true))
                    }
                } label: {
                    DockMenuLabel("Add card")
                }.disabled(note.isEmpty)
                Button("Cluster") {
                    sources.board.cluster(note)
                    camera = nil
                    note = ""
                }.buttonStyle(.dockSecondary)
                    .disabled(note.isEmpty || selected.count < 2)
            }
            HStack {
                DockMenu(outlined: true) {
                    Button("Manual link") { sources.board.connect(.manual) }
                    Button("Supports") { sources.board.connect(.supports) }.disabled(!board.canCite)
                    Button("Contradicts") { sources.board.connect(.contradicts) }.disabled(!board.canCite)
                } label: {
                    DockMenuLabel("Connect first → second")
                }.disabled(selected.count != 2)
                Button("Rename") {
                    if let card = selected.first {
                        sources.board.rename(card.id, to: note)
                        note = ""
                    }
                }.buttonStyle(.dockSecondary).disabled(note.isEmpty || selected.count != 1)
            }
            Text("For evidence, select a source first and a finding second.").dockFont(.metadata)
            TextField("Ask about selection", text: $request, axis: .vertical).textFieldStyle(.dockGlass)
            Divider()
            ForEach(selected) { card in
                HStack {
                    Button(card.title) { focus(card.id) }.buttonStyle(.dockLink).lineLimit(2)
                    Spacer()
                    Button("Remove") { sources.remove(card.id) }.buttonStyle(.dockSecondary)
                }
                if let session = sources.sessions[card.id] {
                    if let fork = AtlasBranch.recent.last(where: {
                        $0.gateway == library.gateway && $0.child == session.scopedID
                    }),
                        let parent = library.sessions.first(where: { $0.scopedID == fork.parent })
                    {
                        Button("Trace to \(parent.displayTitle)") {
                            let id = sources.chat(parent, gateway: library.gateway)
                            focus(id)
                            page = .research
                        }.buttonStyle(.dockLink)
                        if let row = fork.row {
                            AtlasBranchMessage(model: model, session: parent, row: row) { answer in
                                let id = sources.chat(parent, gateway: library.gateway)
                                if let origin = sources.answer(answer, parent: id) {
                                    sources.board.record(.fork, from: origin, to: card.id, detail: "Message #\(row)")
                                    sources.board.selection = [origin]
                                    page = .research
                                }
                            }
                        }
                    }
                    AtlasAnswers(model: model, session: session) { answer in
                        if let id = sources.answer(answer, parent: card.id) { focus(id) }
                    }
                }
            }
            if selected.isEmpty { Text("Add chats or choose outputs on the Shelf. Select cards in order.") }
            Divider()
            ForEach(board.cards) { card in
                Button((board.selection.contains(card.id) ? "✓ " : "+ ") + card.title) {
                    if board.selection.contains(card.id) {
                        sources.board.selection.removeAll { $0 == card.id }
                    } else {
                        focus(card.id)
                    }
                }.buttonStyle(.dockLink).lineLimit(1)
            }
        }.dockFont(.metadata)
    }

    private func create(_ kind: ArtifactAtlas.Kind) {
        if kind == .region {
            if let id = sources.board.annotate(note) { focus(id) }
            note = ""
            return
        }
        let origin = selected.first
        let reference = address.isEmpty ? origin?.reference ?? "" : address
        let source = kind == .quote || kind == .source
        let id = sources.board.add(
            kind, title: kind == .quote ? "Quote" : note,
            excerpt: kind == .quote ? note : "", reference: source ? reference : "")
        if source, address.isEmpty, let origin {
            sources.origins[id] = sources.origins[origin.id] ?? origin.id
        }
        if let origin, source || kind == .finding {
            sources.board.selection = [origin.id, id]
            sources.board.connect(.manual)
        }
        note = ""
        address = ""
        focus(id)
    }

    func focus(_ id: UUID) {
        if !board.selection.contains(id) { sources.board.selection.append(id) }
        if let card = board.card(id) { camera = AtlasCamera(center: card.center) }
    }

    private var explorer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button("Cited summary of selection") { showSummary.toggle() }.buttonStyle(.dockSecondary)
                    .disabled(selected.isEmpty)
                if showSummary { Text(board.summary).textSelection(.enabled) }
                Text("Findings without sources: \(board.unsourced.count)").font(.headline)
                ForEach(board.unsourced, id: \.self) { id in
                    Button(board.card(id)?.title ?? "Finding") { sources.board.selection = [id] }.buttonStyle(.dockLink)
                }
                ForEach(selected) { card in
                    Divider()
                    Text(card.title).font(.headline)
                    Text(card.excerpt).textSelection(.enabled)
                    Text(card.reference).textSelection(.enabled)
                    if let url = URL(string: card.reference),
                        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                    {
                        Link("Open original", destination: url)
                    }
                    if let session = sources.sessions[sources.origins[card.id] ?? card.id]
                        ?? sources.sourceChats[card.id], let open
                    {
                        Button("Open source chat") { open(session) }.buttonStyle(.dockSecondary)
                    }
                    if let record = sources.outputs[card.id] {
                        AtlasPreview(record: record, model: model).frame(minHeight: 200)
                    }
                    ForEach(board.edges.filter { $0.from == card.id || $0.to == card.id }) { edge in
                        let target = edge.from == card.id ? edge.to : edge.from
                        HStack {
                            Button(
                                "\(edge.relation.rawValue) \(edge.from == card.id ? "→" : "←") \(board.card(target)?.title ?? "")"
                            ) {
                                sources.board.selection = [target]
                            }.buttonStyle(.dockLink)
                            Text(edge.detail)
                            if !edge.relation.recorded {
                                Button("Unlink") { sources.board.unlink(edge.id) }.buttonStyle(.dockSecondary)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }
}
