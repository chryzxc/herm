import Foundation
import SwiftUI

struct PullRequestDetailView: View {
    @ObservedObject var center: PullRequestCenterModel
    let onOpenChat: (PullRequestRecord) -> Void
    var isInspector = false

    init(
        center: PullRequestCenterModel, onOpenChat: @escaping (PullRequestRecord) -> Void, isInspector: Bool = false,
        initialTab: Int = 0
    ) {
        _center = ObservedObject(wrappedValue: center)
        _chats = ObservedObject(wrappedValue: center.details.chats)
        self.onOpenChat = onOpenChat
        self.isInspector = isInspector
        _detailTab = State(initialValue: initialTab)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var reviewerRecord: PullRequestRecord?
    @State private var commitDiffTarget: PullRequestCommitDiffTarget?
    @State private var readingGuide = false
    @StateObject private var guide = ReviewGuideCoordinator()
    @ObservedObject private var watches = PullRequestWatchStore.shared
    @Environment(\.chatContextRouter) private var contextRouter
    @State private var detailRefreshID = 0
    @State private var detailTab: Int
    @State private var expandedSheet = false
    @Environment(\.expandedReviewRouter) private var reviewRouter
    @State private var inlineTarget: GitHubInlineCommentTarget?
    @StateObject private var reviewPreferences = PullRequestReviewPreferenceStore()
    @State private var reviewed = Set<String>()
    @AppStorage("review.collapseCompleted") private var collapseCompleted = true
    @State private var threadTarget: String?
    @State private var selectedFileID: String?
    @State private var fileQuery = ""
    @State private var fileTreeProjection:
        (input: PullRequestFileTreeInput, output: PullRequestFileTreeInput.Projection)?
    @State private var detailViewer = UUID()
    @State private var sourceDiffFileIDs: Set<String> = []
    @State private var checksExpanded = true
    @State private var activityExpanded = true
    @State private var showsReviewTimeline = false
    @State private var inspectedActivityID: String?
    @State private var activityProjection: (input: PullRequestActivityInput, items: [GitHubConversationItem])?
    @State private var changesExpanded = true
    @State private var chatExpanded = false
    @ObservedObject private var chats: PullRequestChatStore
    private var commentDraft: String { center.commentDrafts[center.selectedID ?? ""] ?? "" }
    @StateObject private var mutationCoordinator = PullRequestMutationCoordinator()
    @Environment(\.dockTitleRow) private var titleRow

    var body: some View {
        detailPane
            .dockSheet(item: $commitDiffTarget) { target in
                PullRequestCommitDiffView(
                    target: target, client: center.api.client,
                    commitCheckEvidence: center.commitCheckEvidence(for: target.repository)
                )
                .frame(minWidth: 700, minHeight: 560).modifier(ReviewSheetContext())
            }
            .dockSheet(item: $reviewerRecord) { record in
                PullRequestReviewerPicker(record: record, client: center.api.client) {
                    Task { await center.refreshSelectedDetail() }
                }
            }
            .dockSheet(isPresented: $expandedSheet) {
                expandedReview { expandedSheet = false }
                    .frame(minWidth: 900, minHeight: 640).modifier(ReviewSheetContext())
            }
            .dockSheet(isPresented: $readingGuide) {
                if let model = contextRouter?.model, let pr = center.selected {
                    ReviewGuideView(
                        coordinator: guide, model: model,
                        currentIdentity: (pr.headRevision ?? "unknown") + ":" + (pr.baseRevision ?? "unknown"),
                        directory: pr.localPath.isEmpty ? nil : pr.localPath
                    ).modifier(ReviewSheetContext())
                }
            }
            .task(id: hostVisible ? "\(center.selectedID ?? ""):\(center.isRefreshing):\(detailRefreshID)" : nil) {
                guard hostVisible, center.selectedID != nil, !center.isRefreshing else { return }
                await center.loadSelectedDetail()
            }
            .onChange(of: hostVisible ? center.selectedID : nil, initial: true) { _, id in
                center.details.setVisibleSelection(id, for: detailViewer)
            }
            .onDisappear { center.details.setVisibleSelection(nil, for: detailViewer) }
            .onChange(of: [center.selectedID, center.selected?.headRevision, center.selected?.baseRevision]) { _, _ in
                reviewed.removeAll()
                threadTarget = nil
            }
            .onChange(of: center.selectedID) { _, _ in
                chatExpanded = false
                inlineTarget = nil
                commitDiffTarget = nil
                selectedFileID = nil
                fileQuery = ""
                sourceDiffFileIDs.removeAll()
                fileTreeProjection = nil
                checksExpanded = true
                activityExpanded = true
                showsReviewTimeline = false
                inspectedActivityID = nil
                mutationCoordinator.cancel()
            }
            .confirmationDialog(
                "Confirm GitHub change?",
                isPresented: Binding(
                    get: { mutationCoordinator.pending != nil },
                    set: { if !$0 { mutationCoordinator.cancel() } }
                ),
                presenting: mutationCoordinator.pending
            ) { request in
                switch request {
                case .comment:
                    Button("Post comment") {
                        Task {
                            _ = await mutationCoordinator.confirm(request, using: center)
                        }
                    }
                case .status(_, let status):
                    Button(
                        status == .closed ? "Close pull request" : status.rawValue,
                        role: status == .closed ? .destructive : nil
                    ) {
                        Task { _ = await mutationCoordinator.confirm(request, using: center) }
                    }
                }
                Button("Cancel", role: .cancel) { mutationCoordinator.cancel() }
            } message: { request in
                mutationConfirmationMessage(request)
            }
    }

    private func mutationConfirmationMessage(_ request: PullRequestMutationRequest) -> Text {
        switch request {
        case .comment(let record, let body):
            return Text("Post this comment to \(record.repository.id) pull request #\(record.number)?\n\n\(body)")
        case .status(let record, let status):
            if status == .closed {
                return Text("This will close pull request #\(record.number) in \(record.repository.id).")
            }
            if status == .draft { return Text("Convert \(record.reference.title) to a draft pull request?") }
            if status == .reopened { return Text("Reopen \(record.reference.title) on GitHub?") }
            return Text("This will mark pull request #\(record.number) in \(record.repository.id) ready for review.")
        }
    }

    @ViewBuilder private var detailPane: some View {
        // Search rows carry placeholder refs/stats until the detail fetch
        // lands; a failed fetch stores files so this cannot spin forever.
        if let pr = center.selected, pr.changedFiles == nil, center.filesByID[pr.id] == nil {
            detailLoadingPane
        } else if let pr = center.selected {
            VStack(alignment: .leading, spacing: 0) {
                // Header stays above the scroller so scrolled content never draws over or steals clicks from it.
                detailHeader(pr).zIndex(1)
                if detailTab == 0 {
                    GeometryReader { geometry in
                        ScrollView {
                            summary(pr, wide: geometry.size.width >= 840)
                                .dockPadding(.horizontal, isInspector ? DockSpacing.inspectorInset : 24)
                                .background { if isInspector { Color.clear.dockOverlayScroller() } }
                        }.clipped()
                    }
                } else if detailTab == 2 {
                    PullRequestReviewView(
                        model: center.review(for: pr), record: pr, viewer: center.viewerLogin,
                        onChanged: { Task { await center.refreshSelectedDetail() } },
                        horizontalPadding: isInspector ? DockSpacing.inspectorInset : 20,
                        onReviewCode: { detailTab = 1 },
                        onEditComment: { target in
                            guard center.review(for: pr).beginInline(target, record: pr) else { return }
                            inlineTarget = target
                            detailTab = 1
                            if let file = center.filesByID[pr.id]?.first(where: { $0.path == target.path }) {
                                selectedFileID = file.id
                                if !reviewPreferences.expandedFileIDs.contains(file.id) {
                                    reviewPreferences.toggleExpanded(file.id)
                                }
                                sourceDiffFileIDs.insert(file.id)
                            }
                        }
                    )
                } else {
                    code(pr).dockPadding(.horizontal, isInspector ? DockSpacing.inspectorInset : 16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                if !isInspector, let model = contextRouter?.model {
                    PullRequestFloatingChatView(
                        chat: chats.chat(for: pr), store: chats, runtime: model, record: pr, expanded: $chatExpanded
                    )
                    .id(pr.id)
                    .dockPadding(20)
                }
            }
        } else if center.isInitialLoad {
            detailLoadingPane
        } else {
            VStack(spacing: 12) {
                DockIcon(.gitPullRequest, size: 28, color: Color.dockMetadataText)
                Text(center.isRefreshing ? "Loading pull requests…" : "Select a pull request").dockFont(
                    size: 15, weight: .medium)
            }.foregroundStyle(Color.dockMetadataText).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var detailLoadingPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                RepositoryShimmerBlock(width: 72, height: 22, cornerRadius: 7)
                RepositoryShimmerBlock(width: 48, height: 22, cornerRadius: 7)
                Spacer()
                RepositoryShimmerBlock(width: 88, height: 28, cornerRadius: 7)
            }
            .dockPadding(.horizontal, isInspector ? DockSpacing.inspectorInset : 16)
            .frame(height: 52)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        DockLoadingIndicator().controlSize(.small)
                        Text("Loading pull request")
                            .dockFont(.body, weight: .medium)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    RepositoryShimmerBlock(width: nil, height: 28, cornerRadius: 7)
                    RepositoryShimmerBlock(width: 390, height: 28, cornerRadius: 7)
                    HStack(spacing: 10) {
                        RepositoryShimmerBlock(width: 32, height: 32, cornerRadius: 16)
                        RepositoryShimmerBlock(width: 126, height: 12, cornerRadius: 4)
                    }
                    RepositoryShimmerBlock(width: nil, height: 1, cornerRadius: 0)
                    ForEach(0..<5, id: \.self) { index in
                        HStack(spacing: 14) {
                            RepositoryShimmerBlock(width: 88, height: 11, cornerRadius: 4)
                            RepositoryShimmerBlock(
                                width: index.isMultiple(of: 2) ? 236 : 176, height: 11, cornerRadius: 4)
                        }
                    }
                    RepositoryShimmerBlock(width: nil, height: 1, cornerRadius: 0)
                    RepositoryShimmerBlock(width: 112, height: 15, cornerRadius: 5)
                    RepositoryShimmerBlock(width: nil, height: 82, cornerRadius: 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.horizontal, isInspector ? DockSpacing.inspectorInset : 24)
                .dockPadding(.top, 24)
                .dockPadding(.bottom, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading pull request")
    }

    private func detailHeader(_ pr: PullRequestRecord) -> some View {
        let fileIDs = Set((center.filesByID[pr.id] ?? []).map(\.id))
        let inset: CGFloat = isInspector ? DockSpacing.inspectorInset : 16
        return VStack(spacing: 0) {
            // One toolbar row: tabs lead, actions trail. Narrow widths stack the actions beneath.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    detailTabs(pr)
                    Spacer(minLength: 0).background { if titleRow != nil { TitlebarDoubleClickArea() } }
                    detailActions(pr, compact: true)
                }
                HStack(spacing: 12) {
                    detailTabs(pr, compact: true)
                    Spacer(minLength: 0).background { if titleRow != nil { TitlebarDoubleClickArea() } }
                    detailActions(pr, compact: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    detailTabs(pr, compact: true)
                    detailActions(pr, compact: true, wraps: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .dockPadding(.horizontal, inset).dockPadding(.vertical, 8)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }

            if detailTab == 1 {
                HStack(spacing: 8) {
                    Text(pr.headBranch).lineLimit(1).truncationMode(.middle)
                    DockIcon(.arrowRight, size: 12, color: Color.dockMetadataText)
                    Text(pr.baseBranch).lineLimit(1).layoutPriority(1)
                    if !center.filesAreCurrent(for: pr) {
                        Text("Diff may be outdated. Refresh to review.")
                            .dockFont(.metadata).foregroundStyle(Color.dockWarning).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    codeToolbar(fileIDs: fileIDs)
                }
                .dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockMetadataText)
                .dockPadding(.horizontal, inset)
                .frame(height: 38)
                .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
            }
        }
        .background(Color.dockCanvas)
    }
    private func summary(_ pr: PullRequestRecord, wide: Bool) -> some View {
        let layout =
            wide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 36))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 28))
        return VStack(alignment: .leading, spacing: 28) {
            summaryIdentity(pr)
            layout {
                summaryConversation(pr)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        if wide {
                            Color.dockBorder.frame(width: DockLayout.paneDivider)
                                .offset(x: 18)
                                .accessibilityHidden(true)
                        }
                    }
                summarySidebar(pr)
                    .frame(width: wide ? 280 : nil)
                    .frame(maxWidth: wide ? 280 : .infinity, alignment: .leading)
            }
            commentComposer(pr)
        }
        .dockPadding(.top, 24).dockPadding(.bottom, 28)
        .frame(maxWidth: 1240, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func summaryIdentity(_ pr: PullRequestRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DockStatusIcon(state: pr.statusIconState, size: 14)
                Text(pr.repository.id).lineLimit(1).truncationMode(.middle)
                Text("#\(pr.displayNumber)").foregroundStyle(Color.dockMetadataText).layoutPriority(1)
                statusPicker(pr).layoutPriority(1)
                Spacer(minLength: 0)
            }.dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            Text(pr.title)
                .dockFont(.pageTitle).foregroundStyle(Color.dockPrimaryText)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    summaryAuthor(pr)
                    branchRoute(pr)
                }
                VStack(alignment: .leading, spacing: 10) {
                    summaryAuthor(pr)
                    branchRoute(pr)
                }
            }
        }
    }

    private func summaryAuthor(_ pr: PullRequestRecord) -> some View {
        HStack(spacing: 8) {
            authorAvatar(pr)
            Text(pr.author).foregroundStyle(Color.dockPrimaryText)
            if let updatedAt = pr.updatedAt { Text("updated \(pullRequestAge(updatedAt)) ago") }
        }.dockFont(.body).foregroundStyle(Color.dockMetadataText)
    }

    private func summaryConversation(_ pr: PullRequestRecord) -> some View {
        let input = PullRequestActivityInput(
            record: pr, comments: center.commentsByID[pr.id] ?? [],
            commits: center.commitsByID[pr.id] ?? [], events: center.eventsByID[pr.id] ?? [])
        let activity = activityProjection.flatMap { $0.input.id == pr.id ? $0.items : nil }
        return VStack(alignment: .leading, spacing: 28) {
            if pr.body.isEmpty {
                Text("No description provided.").dockFont(.body).foregroundStyle(Color.dockMetadataText)
            } else {
                PullRequestDescription(markdown: pr.body, html: pr.bodyHTML)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            VStack(alignment: .leading, spacing: 16) {
                DockSectionHeader(
                    title: "Activity", count: activity?.count, isExpanded: $activityExpanded,
                    style: DockThemePalette(theme: DockThemeRuntime.current), isContentHeader: true)
                if activityExpanded {
                    VStack(alignment: .leading, spacing: 12) {
                        if let activity, !activity.isEmpty {
                            let position = PullRequestActivityTimeline.position(
                                in: activity, selection: inspectedActivityID)
                            if !center.isLoadingDetail(for: pr.id),
                                !pr.reviewsAvailable || center.commentsByID[pr.id] == nil
                                    || center.commitsByID[pr.id] == nil || center.eventsByID[pr.id] == nil
                            {
                                Text("Some activity is unavailable. Refresh the pull request to retry.")
                                    .dockFont(.body).foregroundStyle(Color.dockWarning)
                            }
                            if activity.count > 1 {
                                DisclosureGroup("Review timeline", isExpanded: $showsReviewTimeline) {
                                    PullRequestActivityTimeline(items: activity, selection: $inspectedActivityID)
                                }
                                .disclosureGroupStyle(DockDisclosureGroupStyle())
                                .onChange(of: showsReviewTimeline) { _, visible in
                                    if !visible { inspectedActivityID = nil }
                                }
                            }
                            GitHubTimelineView(
                                reference: pr.reference, items: position.map { [activity[$0]] } ?? activity,
                                inspecting: position != nil,
                                commitCheckEvidence: center.commitCheckEvidence(for: pr.repository)
                            ) { sha in
                                if let commit = center.commitsByID[pr.id]?.first(where: { $0.id == sha }) {
                                    commitDiffTarget = PullRequestCommitDiffTarget(
                                        repository: pr.repository, commit: commit)
                                }
                            }
                            if let position, case .review = activity[position].activity {
                                Button("View review threads") { detailTab = 2 }.buttonStyle(.dockLink)
                            }
                        } else {
                            Text(
                                activity == nil || center.isLoadingDetail(for: pr.id)
                                    ? "Loading activity…" : "No activity loaded. Refresh to check GitHub."
                            )
                            .dockFont(.body).foregroundStyle(Color.dockMetadataText)
                        }
                    }
                    .transition(.dockPanelReveal)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: hostVisible ? input : nil) {
            guard hostVisible, activityProjection?.input != input else { return }
            let worker = Task.detached(priority: .userInitiated) { input.items() }
            let items = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            if PullRequestActivityTimeline.position(in: items, selection: inspectedActivityID) == nil {
                inspectedActivityID = nil
            }
            activityProjection = (input, items)
        }
    }

    private func summarySidebar(_ pr: PullRequestRecord) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                DockSectionHeader(
                    title: "Changes", isExpanded: $changesExpanded,
                    style: DockThemePalette(theme: DockThemeRuntime.current), isContentHeader: true)
                changeTotals(pr)
                if changesExpanded {
                    PullRequestChangeBreakdownView(
                        files: center.filesByID[pr.id], expectedCount: pr.changedFiles,
                        isCurrent: center.filesAreCurrent(for: pr), isLoading: center.isLoadingDetail(for: pr.id),
                        onReviewFiles: { detailTab = 1 }, embedded: true
                    )
                    .transition(.dockPanelReveal)
                }
            }
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Reviewers").foregroundStyle(Color.dockMetadataText)
                    if pr.summaryReviewers.isEmpty {
                        Text(pr.reviewsAvailable ? "No reviewers" : "Reviewers unavailable")
                            .foregroundStyle(Color.dockSecondaryText)
                    } else {
                        ForEach(pr.summaryReviewers, id: \.self) { reviewer in
                            Text(reviewer).foregroundStyle(Color.dockReview)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !pr.reviewsAvailable {
                            Text("Review history unavailable or incomplete").foregroundStyle(Color.dockSecondaryText)
                        }
                    }
                }
                Spacer(minLength: 0)
                if pr.state == "open" {
                    DockIconButton(icon: .pencilSimple, label: "Edit requested reviewers", hasBackground: false) {
                        reviewerRecord = pr
                    }
                }
            }.dockFont(.body)
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            VStack(alignment: .leading, spacing: 10) {
                ReleaseTrain(current: pr, records: center.records, api: center.api) { center.selectedID = $0 }
                    .id(pr.id)
                DockSectionHeader(
                    title: "Checks", count: pr.checks.isEmpty ? nil : pr.checks.count, isExpanded: $checksExpanded,
                    style: DockThemePalette(theme: DockThemeRuntime.current), isContentHeader: true)
                if checksExpanded { checksSection(pr).transition(.dockPanelReveal) }
            }
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            PullRequestReadinessView(center: center, record: pr, embedded: true)
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            GitHubMetadataView(reference: pr.reference, client: center.api.client, embedded: true) {
                Task { await center.refreshSelectedDetail() }
            }.id(pr.id)
        }
    }

    private func branchRoute(_ pr: PullRequestRecord) -> some View {
        HStack(spacing: 8) {
            DockIcon(.gitBranch, size: 14, color: .dockMerged)
            Text(pr.baseBranch).foregroundStyle(Color.dockPrimaryText)
                .dockPadding(.horizontal, 8).dockPadding(.vertical, 4)
                .dockWell(.sunken)
            DockIcon(.arrowLeft, size: 13, color: .dockMetadataText)
            Text(pr.headBranch).foregroundStyle(Color.dockSecondaryText)
        }.dockFont(.body, weight: .regular, design: .monospaced).lineLimit(1).truncationMode(.middle)
            .help("Merge \(pr.headBranch) into \(pr.baseBranch)")
    }

    private func changeTotals(_ pr: PullRequestRecord) -> some View {
        HStack(spacing: 8) {
            Button {
                detailTab = 1
            } label: {
                Text(pr.changedFiles.map { "\($0) files" } ?? "Changed files")
            }.buttonStyle(.dockLink)
            if let additions = pr.additions { Text("+\(additions)").foregroundStyle(Color.dockSuccess) }
            if let deletions = pr.deletions { Text("−\(deletions)").foregroundStyle(Color.dockDestructive) }
        }.dockFont(.body).monospacedDigit().fixedSize()
    }

    @ViewBuilder
    private func checksSection(_ pr: PullRequestRecord) -> some View {
        if pr.checks.isEmpty {
            HStack(spacing: 12) {
                Text(
                    pr.checksAvailable ? "No checks reported by GitHub." : "Check status unavailable. Refresh to retry."
                )
                .dockFont(.navigation)
                .foregroundStyle(Color.dockMetadataText)
                Spacer()
                DockIconButton(
                    icon: .arrowsClockwise, label: "Refresh checks", isBusy: center.isLoadingDetail, size: 24,
                    style: DockThemePalette(theme: DockThemeRuntime.current)
                ) {
                    center.invalidateSelectedDetail()
                    detailRefreshID += 1
                }
            }
            .dockPadding(.leading, 12)
            .dockPadding(.trailing, 8)
            .frame(minHeight: 44)
        } else {
            VStack(spacing: 0) {
                CheckPipeline(record: pr, center: center).id(pr.id + ":" + (pr.headRevision ?? ""))
                ForEach(pr.checks) { check in
                    HStack(spacing: 13) {
                        DockStatusIcon(state: check.statusIconState, size: 14)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(checkColor(for: check).opacity(0.12)))
                        if let url = check.detailsURL {
                            Link(check.name, destination: url).buttonStyle(.dockLink)
                        } else {
                            Text(check.name)
                        }
                        Spacer()
                        Text(checkPresentation(for: check))
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    .dockFont(.navigation, weight: .medium)
                    .dockPadding(.horizontal, 12)
                    .frame(minHeight: 42)
                    if check.id != pr.checks.last?.id { Divider().dockPadding(.leading, 47) }
                }
            }
        }
    }

    private func commentComposer(_ pr: PullRequestRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Leave a comment").dockFont(.body, weight: .semibold)
            TextEditor(text: center.commentDraft(for: pr.id))
                .dockFont(.body).scrollContentBackground(.hidden)
                .dockPadding(4).frame(height: 104)
                .accessibilityLabel("Comment body")
            HStack {
                Text("\(commentDraft.count)/10000").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                Spacer()
                Button {
                    mutationCoordinator.requestComment(commentDraft, for: pr)
                } label: {
                    GitHubActionLabel(
                        title: center.isPostingComment ? "Posting…" : "Post comment", isBusy: center.isPostingComment)
                }.buttonStyle(.dockPrimary)
                    .disabled(
                        commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || commentDraft.count > 10_000 || center.isPostingComment)
            }
        }
        .dockPadding(16)
        .background(DockThemeShape(cornerRadius: DockLayout.paneRadius).dockSurfaceFill(Color.dockCanvas))
        .overlay(
            DockThemeShape(cornerRadius: DockLayout.paneRadius).stroke(Color.dockBorder, lineWidth: DockLayout.hairline)
        )
    }

    private func checkColor(for check: GitHubCheckSummary) -> Color {
        let conclusion = check.conclusion?.lowercased()
        if ["neutral", "skipped"].contains(conclusion) { return Color.dockMetadataText }
        if conclusion == "success" { return Color.dockSuccess }
        if ["failure", "cancelled", "timed_out", "action_required"].contains(conclusion) {
            return Color.dockDestructive
        }
        return check.isPending ? DockStatusTone.working.color : Color.dockSecondaryText
    }
    private func checkPresentation(for check: GitHubCheckSummary) -> String {
        guard check.status.lowercased() == "completed" else {
            return check.status.lowercased() == "in_progress"
                ? "Running" : (check.isPending ? "Pending" : "Status unknown")
        }
        switch check.conclusion?.lowercased() {
        case "success": return "Passed"
        case "failure": return "Failed"
        case "cancelled": return "Cancelled"
        case "skipped", "neutral": return "Skipped"
        case "timed_out": return "Timed out"
        case "action_required": return "Action required"
        default: return "Status unknown"
        }
    }

    @ViewBuilder
    private func authorAvatar(_ pr: PullRequestRecord) -> some View {
        if let url = pr.authorAvatarURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { avatarFallback }
            }
            .frame(width: 26, height: 26)
            .clipShape(Circle())
        } else {
            avatarFallback
        }
    }
    private var avatarFallback: some View {
        DockIcon(.user, size: 15, color: Color.dockMetadataText)
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.dockSurface2))
    }
    @ViewBuilder
    private func statusPicker(_ pr: PullRequestRecord) -> some View {
        let current: PullRequestStatus = pr.state == "closed" ? .closed : (pr.isDraft ? .draft : .readyForReview)
        if pr.availableStatusActions.isEmpty || pr.viewerCanUpdate != true {
            Label {
                Text(pr.mergedAt != nil ? "Merged" : current.rawValue)
            } icon: {
                DockIcon(pr.presentationIcon, size: 12, color: pr.presentationColor)
            }
            .dockStatusPill(tint: pr.presentationColor)
        } else {
            DockMenu {
                ForEach(pr.availableStatusActions) { status in
                    Button(status.rawValue) { mutationCoordinator.requestStatus(status, for: pr) }
                }
            } label: {
                HStack(spacing: 7) {
                    if center.updatingStatusID == pr.id { DockLoadingIndicator().controlSize(.mini) }
                    if center.updatingStatusID != pr.id {
                        DockIcon(pr.presentationIcon, size: 12, color: pr.presentationColor)
                    }
                    Text(center.updatingStatusID == pr.id ? "Updating status…" : current.rawValue)
                    DockIcon(.caretDown, size: 12, color: Color.dockSecondaryText)
                }
                .dockPadding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    DockThemeShape.action(theme: DockThemeRuntime.current).dockSurfaceFill(
                        pr.presentationColor.opacity(0.12)))
            }
            .disabled(center.isUpdatingStatus)
            .help("Change pull request status")
            .accessibilityLabel("Pull request status: \(current.rawValue)")
        }
    }
    private func pullRequestAge(_ updatedAt: Date) -> String {
        let seconds = max(0, Date().timeIntervalSince(updatedAt))
        if seconds >= 86_400 { return "\(Int(seconds / 86_400))d" }
        if seconds >= 3_600 { return "\(Int(seconds / 3_600))h" }
        return "\(max(1, Int(seconds / 60)))m"
    }
    private func detailTabs(_ pr: PullRequestRecord, compact: Bool = false) -> some View {
        HStack(spacing: 2) {
            DockTabButton(title: "Summary", isSelected: detailTab == 0, height: 28) { detailTab = 0 }
            DockTabSegment(isSelected: detailTab == 1, height: 28, action: { detailTab = 1 }) {
                HStack(spacing: 6) {
                    Text("Changes")
                    if !compact {
                        if let additions = pr.additions { Text("+\(additions)").foregroundStyle(Color.dockSuccess) }
                        if let deletions = pr.deletions { Text("−\(deletions)").foregroundStyle(Color.dockDestructive) }
                    }
                }.monospacedDigit()
            }
            DockTabButton(title: "Reviews", isSelected: detailTab == 2, height: 28) { detailTab = 2 }
        }.dockTabTrack()
            .fixedSize(horizontal: true, vertical: false)
    }

    private func detailActions(_ pr: PullRequestRecord, compact: Bool = false, wraps: Bool = false) -> some View {
        let layout = wraps ? AnyLayout(DockChipFlow(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            DockToolGroup {
                DockIconButton(
                    icon: watches.contains(pr) ? .pushPinSlash : .pushPin,
                    label: watches.contains(pr) ? "Stop watching pull request" : "Watch pull request", size: 28,
                    style: DockThemePalette(theme: DockThemeRuntime.current)
                ) { watches.toggle(pr) }
                GitHubCopyMenu(reference: pr.reference)
                if let url = pr.webURL {
                    GitHubLinkButton(destination: url, accessibilityLabel: "Open pull request on GitHub")
                }
                DockIconButton(
                    icon: .arrowsClockwise, label: "Refresh pull request details",
                    isBusy: center.isLoadingDetail(for: pr.id), size: 28,
                    style: DockThemePalette(theme: DockThemeRuntime.current)
                ) {
                    center.invalidateSelectedDetail()
                    detailRefreshID += 1
                }
                GitHubAuthoringMenu(
                    reference: pr.reference, client: center.api.client, isAdditionalActionPending: guide.requesting,
                    additionalActions: {
                        if contextRouter?.model != nil {
                            Button(
                                guide.requesting
                                    ? "Generating review guide…"
                                    : (hasCurrentGuide(pr) ? "Read review guide" : "Generate review guide"),
                                icon: .bookOpen
                            ) {
                                openReviewGuide(pr)
                            }
                            .disabled(
                                guide.requesting
                                    || (!hasCurrentGuide(pr)
                                        && (guide.uncertain || !center.filesAreCurrent(for: pr)
                                            || !(center.filesByID[pr.id] ?? []).contains { $0.patch?.isEmpty == false }))
                            )
                            .help(ReviewGuideCoordinator.skillTooltip)
                            Divider()
                        }
                    }
                ) {
                    Task { await center.refreshSelectedDetail() }
                }.id(pr.id)
                if isInspector, let contextRouter, contextRouter.model != nil {
                    SendToChatButton(primary: false, outlined: !compact) { destination in
                        let context = ChatContext(pullRequest: pr)
                        if let destination {
                            contextRouter.attach(context, toBot: destination.bot, chat: destination.chat)
                        } else {
                            contextRouter.attachToCurrentChat(context)
                        }
                    } label: {
                        if compact {
                            DockIconButtonLabel(icon: .chatCircleText, size: 28)
                        } else {
                            DockIconLabel("Attach to chat", icon: .chatCircleText)
                        }
                    }
                    .help("Attach to chat")
                    .accessibilityLabel("Attach to chat")
                } else if !isInspector {
                    AttachToChatMenu(icon: true) { ChatContext(pullRequest: pr) }
                }
            }
            if pr.isOpenForWork || pr.mergedAt != nil {
                PullRequestLandingView(
                    record: pr, client: center.api.client, toolbar: true,
                    onLanded: { center.applyLandingSnapshot($0, for: pr) }
                ) {
                    Task { await center.refreshSelectedDetail() }
                }
                .id(pr.id)
            }
        }.controlSize(.small)
            .fixedSize(horizontal: !wraps, vertical: false)
    }

    private func hasCurrentGuide(_ pr: PullRequestRecord) -> Bool {
        guide.session != nil
            && guide.sourceIdentity == (pr.headRevision ?? "unknown") + ":" + (pr.baseRevision ?? "unknown")
    }

    private func openReviewGuide(_ pr: PullRequestRecord) {
        if !hasCurrentGuide(pr), let model = contextRouter?.model {
            guide.start(
                model: model, reviewerProfileID: "default", directory: pr.localPath.isEmpty ? nil : pr.localPath,
                identity: (pr.headRevision ?? "unknown") + ":" + (pr.baseRevision ?? "unknown"),
                documents: (center.filesByID[pr.id] ?? []).compactMap { file in
                    file.patch.map { DiffDocument(path: file.path, patch: $0) }
                },
                partial: (center.filesByID[pr.id] ?? []).contains { $0.patch == nil })
        }
        readingGuide = true
    }

    private func code(_ pr: PullRequestRecord) -> some View {
        let projection = PullRequestFilesProjection.state(
            files: center.filesByID[pr.id],
            isLoading: center.isLoadingDetail(for: pr.id),
            expectedFileCount: pr.changedFiles
        )
        return VStack(alignment: .leading, spacing: 10) {
            switch projection {
            case .loading:
                DockLoadingIndicator("Loading changed files…").foregroundStyle(Color.dockMetadataText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            case .unavailable:
                codeState(
                    title: "Changed files unavailable",
                    detail: "GitHub did not return the expected file data.",
                    actionTitle: "Retry"
                )
            case .empty:
                codeState(
                    title: "No changed files",
                    detail: "GitHub reports that this pull request currently has no changed files.",
                    actionTitle: "Refresh"
                )
            case .loaded(let files):
                HStack(alignment: .top, spacing: 0) {
                    ZStack(alignment: .leading) {
                        if reviewPreferences.showsFileTree {
                            fileTree(files)
                                .padding(.trailing, 14)
                                .transition(DockMotion.reveal(from: .leading, reduceMotion: reduceMotion))
                        }
                    }
                    .clipped()
                    .animation(
                        DockMotion.disclosure(reduceMotion: reduceMotion), value: reviewPreferences.showsFileTree)
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(files) { file in
                                    fileSection(file)
                                        .id(file.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .onChange(of: selectedFileID, initial: true) { old, id in
                            guard let id else { return }
                            withAnimation(DockMotion.scroll(reduceMotion: reduceMotion, mounted: old != id)) {
                                proxy.scrollTo(id, anchor: .top)
                            }
                        }
                        .task(id: threadTarget) {
                            guard let id = threadTarget, let file = selectedFileID else { return }
                            proxy.scrollTo(file, anchor: .top)
                            await Task.yield()
                            if !Task.isCancelled { proxy.scrollTo("thread:" + id, anchor: .center) }
                        }
                        .onChange(of: inlineTarget?.id, initial: true) { _, id in
                            guard let id, let target = inlineTarget,
                                let file = files.first(where: { $0.path == target.path })
                            else { return }
                            proxy.scrollTo(file.id, anchor: .top)
                            Task { @MainActor in
                                await Task.yield()
                                guard inlineTarget?.id == id else { return }
                                withAnimation(DockMotion.scroll(reduceMotion: reduceMotion)) {
                                    proxy.scrollTo("inline-review:" + target.path, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
        .dockPadding(.top, 14)
        .dockPadding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func codeState(title: String, detail: String, actionTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text(detail)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
            Button(actionTitle) {
                center.invalidateSelectedDetail()
                detailRefreshID += 1
            }
            .buttonStyle(.dockSecondary)
            .disabled(center.isLoadingDetail(for: center.selectedID ?? ""))
            .dockPadding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
    }

    /// The inspector's code review, full window: the same pull request on its Code tab.
    private func expandedReview(close: @escaping () -> Void) -> some View {
        DockExpandedPage(
            title: "Code review", subtitle: center.selected.map { "#\($0.number) · \($0.title)" } ?? "", close: close
        ) {
            PullRequestDetailView(center: center, onOpenChat: onOpenChat, isInspector: isInspector, initialTab: 1)
        }
    }

    /// One private note store per PR; the header button and every file diff share it.
    private func revisionNotes(_ pr: PullRequestRecord) -> RevisionNoteStore {
        ReviewDraftStore.shared.notes(
            key: (contextRouter?.model.map { WorkspaceIdentity.session($0) } ?? "global") + ":pr:" + pr.id)
    }

    private func reviewNavigation(_ pr: PullRequestRecord) -> some View {
        let files = (center.filesByID[pr.id] ?? []).map(\.id)
        let count = reviewed.intersection(files).count
        return DockMenu {
            Button("Next unreviewed file", icon: .file) {
                let start = selectedFileID.flatMap { files.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                let order = files.dropFirst(start) + files.prefix(start)
                guard let file = order.first(where: { !reviewed.contains($0) }) else { return }
                threadTarget = nil
                selectedFileID = file
                if !reviewPreferences.expandedFileIDs.contains(file) { reviewPreferences.toggleExpanded(file) }
            }.disabled(files.count == count)
            ForEach([false, true], id: \.self) { forward in
                Button(forward ? "Next review thread" : "Previous review thread", icon: forward ? .arrowDown : .arrowUp)
                {
                    let threads = center.review(for: pr).threads.filter { files.contains($0.path) }
                    guard let id = reviewStep(threads.map(\.id), current: threadTarget, forward: forward),
                        let target = threads.first(where: { $0.id == id })
                    else { return }
                    if !reviewPreferences.expandedFileIDs.contains(target.path) {
                        reviewPreferences.toggleExpanded(target.path)
                    }
                    selectedFileID = target.path
                    threadTarget = id
                }
            }
            Toggle("Collapse reviewed files", isOn: $collapseCompleted)
        } label: {
            Text("\(count)/\(files.count)").dockFont(.metadata).foregroundStyle(Color.dockAccent)
                .dockHoverInset()
        }
        .help("Review progress and navigation").accessibilityLabel("\(count) of \(files.count) files reviewed")
        .task(id: pr.headRevision) {
            let review = center.review(for: pr)
            if review.revision != pr.headRevision { await review.refresh(pr) }
        }
    }

    private func codeToolbar(fileIDs: Set<String>) -> some View {
        HStack(spacing: 4) {
            if let pr = center.selected {
                reviewNavigation(pr)
                RevisionNotesButton(
                    store: revisionNotes(pr), canSend: contextRouter?.model != nil,
                    locate: { note in
                        guard fileIDs.contains(note.path) else { return }
                        selectedFileID = note.path
                        sourceDiffFileIDs.insert(note.path)
                        if !reviewPreferences.expandedFileIDs.contains(note.path) {
                            reviewPreferences.toggleExpanded(note.path)
                        }
                    }
                ) { destination in
                    guard let contextRouter else { return }
                    let store = revisionNotes(pr)
                    let context = store.chatContext(
                        repository: pr.repository.id, projectPath: pr.localPath.isEmpty ? nil : pr.localPath)
                    contextRouter.attachRevisionNotes(
                        context, store: store, currentSession: contextRouter.model?.workflowSession,
                        destination: destination)
                }
                DockMenu {
                    DockMenuSection("Pull request") {
                        Button(
                            watches.contains(pr) ? "Stop watching" : "Watch pull request",
                            icon: watches.contains(pr) ? .bellSlash : .bell
                        ) { watches.toggle(pr) }
                    }
                    Divider()
                    DockMenuSection("Review guide") {
                        ReviewGuideGenerateAction(requesting: guide.requesting, menuRow: true) { reviewerProfileID in
                            guard let model = contextRouter?.model else { return }
                            guide.start(
                                model: model, reviewerProfileID: reviewerProfileID,
                                directory: pr.localPath.isEmpty ? nil : pr.localPath,
                                identity: (pr.headRevision ?? "unknown") + ":" + (pr.baseRevision ?? "unknown"),
                                documents: (center.filesByID[pr.id] ?? []).compactMap { file in
                                    file.patch.map { DiffDocument(path: file.path, patch: $0) }
                                },
                                partial: (center.filesByID[pr.id] ?? []).contains { $0.patch == nil })
                            readingGuide = true
                        }.disabled(
                            guide.requesting || guide.uncertain || !center.filesAreCurrent(for: pr)
                                || contextRouter?.model == nil)
                        if guide.session != nil || guide.requesting {
                            Button("Read guide", icon: .bookOpen) { readingGuide = true }
                        }
                        if let session = guide.session {
                            Button("Open review conversation", icon: .chatCircle) {
                                contextRouter?.model?.resumeSession(session)
                                contextRouter?.onOpened(session.id)
                            }
                        }
                        if guide.requesting {
                            HStack(spacing: 8) {
                                DockLoadingIndicator().controlSize(.small)
                                Text("Starting review…").dockFont(.body)
                            }.foregroundStyle(Color.dockSecondaryText).dockPadding(8)
                        }
                    }
                    if watches.error != nil { Text("Watch unavailable. Try again.").dockFont(.body).dockPadding(8) }
                } label: {
                    PullRequestReviewToolbarIcon(
                        name: .dotsThree, accessibilityLabel: "Review actions", tooltip: "Review actions")
                }
                .fixedSize()
                .help("Review actions")
            }
            DockMenu {
                Toggle("Enable word wrap", isOn: $reviewPreferences.wordWrap)
                Toggle("Enable rich preview", isOn: $reviewPreferences.richPreview)
                Toggle("Enable word diffs", isOn: $reviewPreferences.wordDiffs)
            } label: {
                PullRequestReviewToolbarIcon(
                    name: .sliders, accessibilityLabel: "Review options", tooltip: "Review options")
            }
            // `.borderlessButton` drops custom-shape labels on macOS, leaving only the indicator.
            .buttonStyle(.dockHover)
            .fixedSize()
            .help("Review options")

            Button {
                reviewPreferences.setAllExpanded(fileIDs)
            } label: {
                PullRequestReviewToolbarIcon(
                    name: reviewPreferences.expandedFileIDs.isSuperset(of: fileIDs)
                        ? .arrowsInLineVertical : .caretUpDown,
                    accessibilityLabel: reviewPreferences.expandedFileIDs.isSuperset(of: fileIDs)
                        ? "Collapse all diffs" : "Expand all diffs",
                    tooltip: reviewPreferences.expandedFileIDs.isSuperset(of: fileIDs)
                        ? "Collapse all diffs" : "Expand all diffs"
                )
            }
            .buttonStyle(.dockHover)
            .help(reviewPreferences.expandedFileIDs.isSuperset(of: fileIDs) ? "Collapse all diffs" : "Expand all diffs")

            Button {
                reviewPreferences.diffMode = reviewPreferences.diffMode == .unified ? .split : .unified
            } label: {
                PullRequestReviewToolbarIcon(
                    name: reviewPreferences.diffMode == .unified ? .columns : .rows,
                    accessibilityLabel:
                        "Switch to \(reviewPreferences.diffMode == .unified ? "split" : "unified") diff",
                    tooltip: "Switch to \(reviewPreferences.diffMode == .unified ? "split" : "unified") diff"
                )
            }
            .buttonStyle(.dockHover)
            .help("Switch to \(reviewPreferences.diffMode == .unified ? "split" : "unified") diff")

            if isInspector {
                Button {
                    if reviewRouter?.present(expandedReview { reviewRouter?.close() }) != true { expandedSheet = true }
                } label: {
                    PullRequestReviewToolbarIcon(
                        name: .arrowsOutSimple, accessibilityLabel: "Expand review", tooltip: "Expand review")
                }
                .buttonStyle(.dockHover)
                .help("Expand review")
            }

            DockSidebarToggle(isCollapsed: !reviewPreferences.showsFileTree, edge: .leading, panel: "file tree") {
                reviewPreferences.showsFileTree.toggle()
            }
        }
        .frame(height: 34)
    }

    private func fileTree(_ files: [PullRequestFile]) -> some View {
        let input = PullRequestFileTreeInput(files: files, query: fileQuery)
        let current = fileTreeProjection.flatMap { $0.input == input ? $0.output : nil }
        let visible = files.filter { fileQuery.isEmpty || $0.path.localizedCaseInsensitiveContains(fileQuery) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("PR files")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                Text("\(visible.count)/\(files.count)")
                    .dockFont(.metadata, weight: .regular)
                    .foregroundStyle(Color.dockMetadataText)
                    .dockPill()
                Spacer(minLength: 4)
                if let current { PullRequestDiffStat(additions: current.additions, deletions: current.deletions) }
            }
            .dockPadding(.horizontal, 12)
            .frame(height: 36)

            DockSearchField(placeholder: "Filter PR tree", text: $fileQuery).dockPadding(8)
            if visible.isEmpty { Text("Changes hidden by filter").dockFont(.metadata).dockPadding(8) }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    PullRequestVolumeMap(files: visible) { id in
                        selectedFileID = id
                        sourceDiffFileIDs.insert(id)
                        if !reviewPreferences.expandedFileIDs.contains(id) { reviewPreferences.toggleExpanded(id) }
                    }
                    ForEach(current?.nodes ?? []) { node in
                        PullRequestFileTreeRow(
                            node: node,
                            file: node.fileID.flatMap { current?.filesByID[$0] },
                            // Folders have no fileID; comparing optionals would highlight them all when nothing is selected.
                            isSelected: node.fileID != nil && selectedFileID == node.fileID
                        ) {
                            guard let fileID = node.fileID else { return }
                            selectedFileID = fileID
                            if !reviewPreferences.expandedFileIDs.contains(fileID) {
                                reviewPreferences.toggleExpanded(fileID)
                            }
                        }
                    }
                }
                .dockPadding(.horizontal, 6)
                .dockPadding(.bottom, 8)
            }
        }
        .frame(width: 240, alignment: .leading)
        .overlay(alignment: .trailing) { Color.dockBorder.frame(width: DockLayout.paneDivider) }
        .task(id: hostVisible ? input : nil) {
            guard hostVisible, fileTreeProjection?.input != input else { return }
            if !input.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            let worker = Task.detached(priority: .userInitiated) { input.project() }
            let output = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            fileTreeProjection = (input, output)
        }
    }

    private func fileSection(_ file: PullRequestFile) -> some View {
        let expanded = reviewPreferences.expandedFileIDs.contains(file.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                DockIconButton(
                    icon: .checkCircle,
                    label: reviewed.contains(file.id) ? "Mark \(file.path) unreviewed" : "Mark \(file.path) reviewed",
                    help: reviewed.contains(file.id) ? "Reviewed" : "Mark reviewed",
                    isOn: reviewed.contains(file.id)
                ) {
                    if reviewed.contains(file.id) {
                        reviewed.remove(file.id)
                    } else {
                        reviewed.insert(file.id)
                        if collapseCompleted && expanded { reviewPreferences.toggleExpanded(file.id) }
                    }
                }.disabled(center.selected.map { !center.filesAreCurrent(for: $0) } ?? true)
                Button {
                    selectedFileID = file.id
                    withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) {
                        reviewPreferences.toggleExpanded(file.id)
                    }
                } label: {
                    HStack(spacing: 8) {
                        DockIcon(.caretRight, size: 13, color: Color.dockMetadataText)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        PullRequestFileIcon(path: file.path, size: 15)
                        Text(file.path).dockFont(.body, weight: .semibold, design: .monospaced).lineLimit(1)
                        Text(file.status.uppercased())
                            .dockFont(.metadata, weight: .bold, design: .monospaced)
                            .foregroundStyle(Color.dockMetadataText)
                        Spacer()
                        HStack(spacing: 8) {
                            Text("+\(file.additions)").foregroundStyle(Color.dockSuccess)
                            Text("−\(file.deletions)").foregroundStyle(Color.dockDestructive)
                        }.dockFont(.metadata, weight: .regular, design: .monospaced)
                    }
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPadding(.horizontal, 10)
                    .frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    fileContent(file)
                    if let pr = center.selected {
                        PullRequestThreadListView(
                            model: center.review(for: pr), record: pr, path: file.path, target: threadTarget
                        )
                        .dockPadding(8)
                    }
                }
                .transition(.dockPanelReveal)
            }
        }
        .background(Color.dockCanvas)
        .clipShape(DockThemeShape.action(theme: DockThemeRuntime.current))
        .overlay(
            DockThemeShape.action(theme: DockThemeRuntime.current).stroke(
                Color.dockBorderLight, lineWidth: 0.5))
    }

    @ViewBuilder
    private func fileContent(_ file: PullRequestFile) -> some View {
        if reviewPreferences.richPreview, !sourceDiffFileIDs.contains(file.id), let patch = file.patch,
            isMarkdown(file.path)
        {
            VStack(alignment: .leading, spacing: 6) {
                Text("CHANGED LINES PREVIEW · OMITTED CONTENT IS NOT SHOWN").dockFont(
                    size: 9, weight: .bold, design: .monospaced
                ).foregroundStyle(Color.dockMetadataText)
                MarkdownMessageView(markdown: previewMarkdown(from: patch)).dockPadding(12).frame(
                    maxWidth: .infinity, alignment: .leading
                ).background(Color.dockSurface2)
                Button("Show source diff") { sourceDiffFileIDs.insert(file.id) }.buttonStyle(.dockCompact).dockFont(
                    .compactStatus, weight: .semibold)
            }.dockPadding(8)
        } else if reviewPreferences.richPreview, !sourceDiffFileIDs.contains(file.id), isImage(file.path),
            let url = file.webURL
        {
            VStack(alignment: .leading, spacing: 6) {
                AsyncImage(url: imagePreviewURL(for: url)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit().frame(maxHeight: 420)
                    } else {
                        Text("Image preview unavailable. Open on GitHub to view this file.").foregroundStyle(
                            Color.dockMetadataText)
                    }
                }
                Button("Show source diff") { sourceDiffFileIDs.insert(file.id) }.buttonStyle(.dockCompact).dockFont(
                    .compactStatus, weight: .semibold)
            }.dockPadding(8)
        } else if let patch = file.patch {
            diffPatch(patch, file: file)
        } else {
            HStack {
                Text("Binary or truncated patch").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                Spacer()
                if let url = file.webURL { Link("Open on GitHub", destination: url).buttonStyle(.dockLink) }
            }.dockPadding(12)
        }
    }

    private func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown", "mdown"].contains((path as NSString).pathExtension.lowercased())
    }
    private func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "svg"].contains((path as NSString).pathExtension.lowercased())
    }
    private func imagePreviewURL(for url: URL) -> URL {
        guard url.host?.lowercased() == "github.com" else { return url }
        let components = url.path.split(separator: "/").map(String.init)
        guard components.count > 4, components[2] == "blob" else { return url }
        let rawPath = Array(components[0...1]) + Array(components.dropFirst(3))
        return URL(string: "https://raw.githubusercontent.com/\(rawPath.joined(separator: "/"))") ?? url
    }
    private func previewMarkdown(from patch: String) -> String {
        PullRequestDiffPresentation.lines(patch).filter {
            $0.kind != .deletion && $0.kind != .hunk && $0.kind != .metadata
        }.map { $0.kind == .addition ? String($0.text.dropFirst()) : $0.text }.joined(separator: "\n")
    }

    @ViewBuilder
    private func diffPatch(_ patch: String, file: PullRequestFile) -> some View {
        let capturedRecord = center.selected
        SharedDiffView(
            patch: patch, path: file.path, preferredSplit: reviewPreferences.diffMode == .split,
            wraps: reviewPreferences.wordWrap, wordDiffs: reviewPreferences.wordDiffs,
            onComment: (capturedRecord.map {
                $0.state == "open" && $0.headRevision != nil && center.filesAreCurrent(for: $0)
            } ?? false)
                ? { line in
                    if let pr = capturedRecord, center.selected?.id == pr.id,
                        center.selected?.headRevision == pr.headRevision, center.filesAreCurrent(for: pr),
                        let revision = pr.headRevision, pr.state == "open", let number = line.newLine ?? line.oldLine
                    {
                        let target = GitHubInlineCommentTarget(
                            path: file.path, line: number,
                            side: line.newLine == nil ? "LEFT" : "RIGHT", revision: revision)
                        if center.review(for: pr).beginInline(target, record: pr) { inlineTarget = target }
                    }
                } : nil,
            contextLoader: { lines in
                guard let pr = center.selected, center.filesAreCurrent(for: pr) else {
                    throw GitHubRequestError.changed
                }
                let service = PullRequestContextService(client: center.review(for: pr).service.client)
                let value = try await service.expand(record: pr, file: file, patch: patch, lines: lines)
                guard center.selected?.id == pr.id, center.filesAreCurrent(for: pr),
                    center.selected?.headRevision == pr.headRevision
                else { throw GitHubRequestError.changed }
                return value
            }, projectPath: capturedRecord?.localPath,
            comparison: center.selected.map(DiffComparisonIdentity.pullRequest),
            revisionNotes: center.selected.map(revisionNotes),
            reviewAccessory: capturedRecord.map { pr in
                AnyView(
                    PullRequestInlineReview(
                        model: center.review(for: pr), record: pr,
                        document: DiffDocument(path: file.path, patch: patch), target: $inlineTarget))
            }
        )
        .environment(\.revisionNotesInHeader, true)
        .id(
            (contextRouter?.model.map { WorkspaceIdentity.session($0) } ?? "global") + ":" + (center.selected?.id ?? "")
                + ":" + file.path)
    }

}
