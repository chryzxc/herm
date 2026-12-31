import SwiftUI

struct LocalReviewWorkspace: View {
    var owningSession: HermesSession?
    var closeAction: (() -> Void)?
    var onOpenConversation: ((HermesSession) -> Void)?
    let path: String
    private let guideOwner: QuickDestination
    let model: DockModel
    @StateObject private var review: LocalReviewModel
    @State private var scope = RepositoryComparison.Scope.working
    @State private var reference = "HEAD"
    @State private var ignoreWhitespace = false
    @State private var query = ""
    @State private var search = ""
    @State private var searchIndex = 0
    @State private var projectedSearch = ""
    @State private var projectedComparison = 0
    @State private var projection = DiffSearch.Projection(files: [], matches: [])

    private struct SearchRequest: Equatable {
        let search: String
        let filter: String
        let revision: Int
    }

    private var searchRequest: SearchRequest {
        SearchRequest(search: search, filter: query, revision: review.patchRevision)
    }
    @FocusState private var searchFocused: Bool
    @State private var references: [String] = []
    @State private var navigatorWidth: CGFloat = 280
    @State private var restoring = true
    private var presentationIdentity: String {
        WorkspaceIdentity.session(profileID: guideOwner.profileID, sessionID: guideOwner.sessionID) + ":review:" + path
    }
    @State private var selected: String?
    @State private var requestID = 0
    @State private var readingGuide = false
    @StateObject private var guide = ReviewGuideCoordinator()
    @Environment(\.chatContextRouter) private var contextRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.expandedReviewRouter) private var workspaceRouter
    init(
        owningSession: HermesSession? = nil, closeAction: (() -> Void)? = nil,
        onOpenConversation: ((HermesSession) -> Void)? = nil, path: String, model: DockModel
    ) {
        let capturedSession = owningSession ?? model.workflowSession
        self.owningSession = capturedSession
        guideOwner = ReviewGuideCoordinator.ownerDestination(
            session: capturedSession, fallbackProfileID: model.profileScopeID)
        self.closeAction = closeAction
        self.onOpenConversation = onOpenConversation
        self.path = path
        self.model = model
        let identity = WorkspaceIdentity.session(
            profileID: guideOwner.profileID, sessionID: guideOwner.sessionID)
        _review = StateObject(
            wrappedValue: LocalReviewModel(
                revisionNotes: ReviewDraftStore.shared.notes(key: identity + ":repository:" + path)))
    }
    private var files: [String] {
        query.isEmpty || projectedComparison != review.comparisonRevision
            ? review.comparison?.files ?? [] : projection.files
    }
    private var matches: [DiffSearchMatch] {
        search == projectedSearch && projectedComparison == review.comparisonRevision ? projection.matches : []
    }
    private var activeMatch: DiffSearchMatch? { matches.indices.contains(searchIndex) ? matches[searchIndex] : nil }
    private func moveMatch(_ delta: Int) {
        guard !matches.isEmpty else { return }
        searchIndex = (searchIndex + delta + matches.count) % matches.count
        if !files.contains(matches[searchIndex].path) { query = "" }
        selected = matches[searchIndex].path
    }
    var body: some View {
        let request = searchRequest
        return DockExpandedPage(
            title: "Review changes", subtitle: "Local Git comparison", onRefresh: { requestID += 1 },
            isRefreshing: review.loading, close: { if let closeAction { closeAction() } else { dismiss() } }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    comparisonControls(layout: AnyLayout(HStackLayout(spacing: 8)))
                        .fixedSize(horizontal: true, vertical: false)
                    comparisonControls(layout: AnyLayout(DockChipFlow(spacing: 8)))
                }
                .fixedSize(horizontal: false, vertical: true)
                .dockFont(.body).dockPadding(.horizontal, 16).dockPadding(.bottom, 12)
                HStack {
                    TextField("Find in loaded comparison", text: $search).textFieldStyle(.dockGlass).focused(
                        $searchFocused
                    )
                    .onSubmit { moveMatch(1) }
                    Text(
                        "\(matches.isEmpty ? 0 : searchIndex + 1) / \(matches.count)"
                            + (matches.count >= 10_000 ? "+" : "")
                    ).dockFont(.metadata)
                    DockToolGroup {
                        DockIconButton(icon: .caretUp, label: "Previous match") { moveMatch(-1) }
                        DockIconButton(icon: .caretDown, label: "Next match") { moveMatch(1) }
                    }.disabled(matches.isEmpty)
                }.dockPadding(.horizontal, 16).dockPadding(.bottom, 10)
                HStack {
                    Text("Local · \(scope.rawValue) · \(files.count) of \(review.comparison?.files.count ?? 0)")
                    if !query.isEmpty { Text(query).lineLimit(1).truncationMode(.middle) }
                    if ignoreWhitespace { Text("Ignoring whitespace") }
                    if !query.isEmpty || ignoreWhitespace {
                        Button("Reset filters") {
                            query = ""
                            ignoreWhitespace = false
                        }.buttonStyle(.dockSecondary)
                    }
                }.dockFont(.metadata).dockPadding(.horizontal, 16).dockPadding(.bottom, 8)
                Divider().overlay(Color.dockBorderLight)
                let detail = ScrollView {
                    if let selected, files.contains(selected), let diff = review.patches[selected]?.diff {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(selected).dockFont(.body, weight: .semibold).textSelection(.enabled)
                            SharedDiffView(
                                patch: diff.text, path: selected,
                                contextLoader: { lines in
                                    try await RepositoryComparisonService.expandedPatch(
                                        path: path, file: selected,
                                        arguments: review.comparison?.arguments ?? ["diff", "--no-ext-diff"],
                                        original: diff.text, lines: lines,
                                        renameSource: review.comparison?.renameSources[selected])
                                }, projectPath: path, reveal: activeMatch?.path == selected ? activeMatch : nil,
                                owningSession: owningSession,
                                comparison: review.comparison.map {
                                    DiffComparisonIdentity.local(path: path, comparison: $0)
                                }, revisionNotes: review.revisionNotes,
                                blameLoader: { document in
                                    guard let comparison = review.comparison else {
                                        return DiffBlame(reason: "Blame unavailable for this comparison.")
                                    }
                                    return await RepositoryComparisonService.blame(
                                        path: path, file: selected, comparison: comparison, document: document)
                                })
                            if diff.isTruncated {
                                Text("Partial diff · display limit reached").foregroundStyle(Color.dockWarning)
                            }
                        }.dockPadding(12)
                    } else if review.loading {
                        DockLoadingState(title: "Loading changes…").dockPadding(12)
                    } else {
                        emptyComparison.dockPadding(12)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if files.isEmpty {
                    detail
                } else {
                    DockWorkspaceSplit(
                        leading: ChangeNavigator(
                            files: files, volumes: files.compactMap { review.patches[$0]?.volume }, selected: $selected
                        ).frame(minWidth: 220, idealWidth: 280, maxWidth: 360),
                        trailing: detail.frame(minWidth: 400),
                        minimumLeadingWidth: 220,
                        maximumLeadingWidth: 360, minimumTrailingWidth: 400, leadingWidth: $navigatorWidth
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    if !files.isEmpty || review.stale {
                        Text(
                            review.error.map { (review.stale ? "Stale comparison · " : "") + $0 }
                                ?? (review.partial
                                    ? "Partial coverage · search includes loaded content only"
                                    : "\(review.patches.count) files loaded")
                        )
                        .dockFont(.body).foregroundStyle(
                            review.error == nil ? Color.dockSecondaryText : Color.dockWarning
                        ).lineLimit(2)
                    }
                    Spacer()
                    if guide.session != nil || guide.requesting {
                        Button("Read guide") { readingGuide = true }.buttonStyle(.dockCompact)
                    }
                    if let session = guide.session {
                        Button("Open review conversation") {
                            openConversation(session)
                        }.buttonStyle(.dockCompact)
                    }
                    ReviewGuideGenerateAction(requesting: guide.requesting) { requestGuide(reviewerProfileID: $0) }
                        .disabled(
                            review.loading || guide.requesting || guide.uncertain || review.patches.isEmpty
                                || review.error != nil)
                }.dockPadding(12)
                if let source = guide.sourceIdentity, source != review.comparison?.identity {
                    Text("Review guide source changed · generate a new guide after reviewing this comparison.")
                        .dockFont(.body).foregroundStyle(Color.dockWarning).dockPadding(.horizontal, 12)
                }
                if let message = guide.message {
                    Text(message).dockFont(.body).foregroundStyle(Color.dockSecondaryText).dockPadding(
                        .horizontal, 12
                    ).dockPadding(.bottom, 8)
                }
            }
        }.dockSheet(isPresented: $readingGuide) {
            ReviewGuideView(
                coordinator: guide, model: model, currentIdentity: review.comparison?.identity ?? "", directory: path,
                onOpenConversation: openConversation
            ).modifier(ReviewSheetContext())
        }
        .background(Color.dockCanvas)
        .frame(minWidth: 800, idealWidth: 1100, minHeight: 560, idealHeight: 760)
        .background {
            Button("Find comparison") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).hidden()
        }
        .task(id: presentationIdentity) {
            restoring = true
            if let saved = WorkspacePresentationStore.shared.loadReferences(
                ReviewWorkspacePresentation.self, identity: presentationIdentity)
            {
                scope = RepositoryComparison.Scope(rawValue: saved.scope) ?? .working
                reference = saved.reference
                selected = saved.file.flatMap { RepositoryService.isSafeRelativePath($0) ? $0 : nil }
                navigatorWidth = CGFloat(min(360, max(220, saved.navigatorWidth)))
            }
            restoring = false
            references = await RepositoryComparisonService.references(path: path)
        }
        .onChange(of: selected) { _, _ in savePresentation() }
        .onChange(of: navigatorWidth) { _, _ in savePresentation() }
        .onChange(of: scope) { _, _ in savePresentation() }
        .onChange(of: reference) { _, _ in savePresentation() }
        .onChange(of: files) { _, visible in
            selected = LocalReviewPresentation.selection(
                selected, visible: visible, hasComparison: review.comparison != nil,
                pending: review.loading
                    && selected.map {
                        (review.comparison?.files.contains($0) ?? false) && review.patches[$0] == nil
                    } == true)
        }
        .task(id: request) {
            guard !Task.isCancelled, request == searchRequest else { return }
            if request.search.isEmpty && request.filter.isEmpty {
                applyProjection(.init(files: [], matches: []), search: request.search)
                return
            }
            // A burst of arriving patches or keystrokes needs only its latest projection.
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            guard request == searchRequest else { return }
            let result = await DiffSearch.project(
                search: request.search, filter: request.filter,
                files: review.comparison?.files ?? [], patches: review.patches)
            guard !Task.isCancelled, request == searchRequest else { return }
            applyProjection(result, search: request.search)
        }
        .task(id: "\(path):\(scope.rawValue):\(ignoreWhitespace):\(requestID)") {
            await review.load(path: path, scope: scope, reference: reference, ignoreWhitespace: ignoreWhitespace)
            if selected == nil || !files.contains(selected ?? "") { selected = files.first }
        }
    }
    private func applyProjection(_ result: DiffSearch.Projection, search term: String) {
        let newComparison = projectedComparison != review.comparisonRevision
        let previousMatches = newComparison ? [] : projection.matches
        let newSearch = projectedSearch != term
        projectedSearch = term
        projectedComparison = review.comparisonRevision
        projection = result
        guard newSearch || newComparison || previousMatches != result.matches else { return }
        searchIndex =
            newSearch || newComparison
            ? 0
            : LocalReviewPresentation.matchIndex(previous: previousMatches, index: searchIndex, current: result.matches)
        if result.matches.indices.contains(searchIndex) {
            let match = result.matches[searchIndex]
            if newSearch || !files.contains(match.path) { query = "" }
            selected = match.path
        }
    }

    private func comparisonControls(layout: AnyLayout) -> some View {
        layout {
            DockOptionPicker(
                label: "Comparison", selection: $scope,
                options: RepositoryComparison.Scope.allCases.map { ($0, $0.rawValue) })
            if scope == .branch || scope == .commit {
                TextField("Local Git reference", text: $reference).textFieldStyle(.dockGlass)
                    .frame(width: 150).onSubmit { requestID += 1 }
                DockMenu(outlined: true) {
                    ForEach(references, id: \.self) { value in
                        Button(value) {
                            reference = value
                            requestID += 1
                        }
                    }
                    if references.isEmpty { Text("No local references available") }
                } label: {
                    Text("Choose reference")
                }
            }
            Toggle("Ignore whitespace", isOn: $ignoreWhitespace).toggleStyle(.dockSwitch)
            DockSearchField(placeholder: "Filter files or loaded changes", text: $query).frame(width: 200)
        }
    }
    @ViewBuilder private var emptyComparison: some View {
        if review.error != nil {
            DockEmptyState(title: "Comparison unavailable", detail: review.error, icon: .gitDiff) {
                Button("Retry") { requestID += 1 }.buttonStyle(.dockSecondary)
            }
        } else if !query.isEmpty && files.isEmpty {
            DockEmptyState(title: "No files match this filter", icon: .magnifyingGlass) {
                Button("Clear filter") { query = "" }.buttonStyle(.dockSecondary)
            }
        } else if files.isEmpty && ignoreWhitespace {
            DockEmptyState(title: "No changes visible with whitespace ignored", icon: .gitDiff) {
                Button("Show whitespace changes") { ignoreWhitespace = false }.buttonStyle(.dockSecondary)
            }
        } else if let first = files.first {
            DockEmptyState(title: "Choose a changed file", detail: "Select a file in the map or list.", icon: .files) {
                Button("Open first file") { selected = first }.buttonStyle(.dockSecondary)
            }
        } else {
            DockEmptyState(
                title: "No changes in this comparison", detail: "Try another comparison or refresh.", icon: .gitDiff
            ) {
                Button("Refresh") { requestID += 1 }.buttonStyle(.dockSecondary)
            }
        }
    }

    private func openConversation(_ session: HermesSession) {
        if let onOpenConversation {
            onOpenConversation(session)
            return
        }
        if let workspaceRouter {
            workspaceRouter.closeAll(restoreFocus: false)
        } else {
            closeAction?()
            if closeAction == nil { dismiss() }
        }
        model.resumeSession(session)
        contextRouter?.onOpened(session.id)
    }

    private func savePresentation() {
        guard !restoring else { return }
        WorkspacePresentationStore.shared.saveReferences(
            ReviewWorkspacePresentation(
                scope: scope.rawValue, reference: reference,
                file: selected, navigatorWidth: Double(navigatorWidth)), identity: presentationIdentity)
    }
    private func requestGuide(reviewerProfileID: String?) {
        guard let comparison = review.comparison else { return }
        guide.start(
            model: model, owner: guideOwner, reviewerProfileID: reviewerProfileID, directory: path,
            identity: comparison.identity,
            documents: review.patches.keys.sorted().compactMap {
                review.patches[$0]?.document
            }, partial: review.partial)
        readingGuide = true
    }
}
