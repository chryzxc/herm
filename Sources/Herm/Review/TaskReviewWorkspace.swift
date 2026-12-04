import SwiftUI

/// A read-only route from Tasks: no mutable ref picker, implicit chat target, or cloud guide.
struct TaskReviewWorkspace: View {
    let route: TaskReviewRoute
    let title: String
    let control: ControlCenterModel
    let model: DockModel
    let onSessionOpened: (String) -> Void
    let close: () -> Void
    @StateObject private var review = LocalReviewModel()
    @State private var selected: String?
    @State private var reload = 0
    @State private var navigatorWidth: CGFloat = 242
    @State private var width: CGFloat = 0
    @State private var priorRange: TaskReviewRange?
    @State private var showingDelta = false
    @State private var remembered = false
    @State private var action: Task<Void, Never>?
    @State private var actionMessage: String?
    @State private var showingFeedback = false
    @State private var feedback = ""

    private var files: [String] { review.comparison?.files ?? [] }
    private var range: TaskReviewRange { (showingDelta ? priorRange : nil) ?? route.evidence.range }
    private var complete: Bool {
        review.comparison?.revision == "\(range.base)..\(range.head)" && !review.loading
            && !review.partial && !review.stale && review.error == nil
    }

    var body: some View {
        DockExpandedPage(
            title: title,
            subtitle: "Run \(route.evidence.runID) · \(route.evidence.implementer)",
            onRefresh: { reload &+= 1 }, isRefreshing: review.loading,
            showsClose: false, close: close
        ) {
            Button("Back to task", action: close)
                .buttonStyle(.dockSecondary)
                .keyboardShortcut(.cancelAction)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(range.base.prefix(8))…\(range.head.prefix(8))")
                        .dockFont(.metadata, design: .monospaced)
                        .help("\(range.base)..\(range.head)")
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    if width < 680, !files.isEmpty { filePicker }
                    if width >= 680 { Text("\(files.count) changed files").dockFont(.metadata) }
                }
                .foregroundStyle(Color.dockSecondaryText)
                .dockPadding(.horizontal, 16)
                .dockPadding(.vertical, 8)
                Divider()
                if width >= 680, !files.isEmpty {
                    FullscreenPanelSplitView(
                        leading: List(files, id: \.self, selection: $selected) { file in
                            Text(file).dockFont(.body).tag(file).help(file)
                        }
                        .listStyle(.sidebar)
                        .scrollContentBackground(.hidden),
                        trailing: diffPane, leadingFraction: nil, initialLeadingWidth: navigatorWidth,
                        minimumLeadingWidth: 220, maximumLeadingWidth: 360, minimumTrailingWidth: 400,
                        leadingWidth: $navigatorWidth)
                } else {
                    diffPane
                }
                actions
                if review.partial || review.stale {
                    Text(review.stale ? "This comparison is no longer current." : "Partial comparison")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockWarning)
                        .dockPadding(12)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
        }
        .task(id: range.base + ":\(reload)") {
            await review.loadTaskReview(route, range: range) { await control.isTaskReviewCurrent(route) }
            if !Task.isCancelled, selected.map({ !files.contains($0) }) ?? true { selected = files.first }
        }
        .task(id: route) { await loadBaseline() }
        .onDisappear { action?.cancel() }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 5) {
            DockChipFlow(spacing: 8) {
                if priorRange != nil {
                    Button(showingDelta ? "Show full revision" : "Since last review") {
                        showingDelta.toggle()
                    }.buttonStyle(.dockSecondary).disabled(action != nil || review.loading)
                }
                if remembered {
                    Text("Revision remembered").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                } else {
                    Button("Remember this revision", action: remember)
                        .buttonStyle(.dockSecondary).disabled(!complete || showingDelta || action != nil)
                }

                if action != nil { DockLoadingIndicator().controlSize(.small) }
            }
            if let actionMessage {
                Text(actionMessage).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
        }
        .dockButtonSize(.compact)
        .dockPadding(.horizontal, 16)
        .dockPadding(.vertical, 10)
    }

    private var feedbackEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Feedback stays in the work session's composer until you send it.")
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            TextEditor(text: $feedback)
                .frame(minHeight: 90)
                .accessibilityLabel("Feedback draft")
            Button("Stage in chat") {
                showingFeedback = false
                openSession(feedback.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .buttonStyle(.dockPrimary)
            .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .dockPadding(12)
        .frame(width: 320)
    }

    private func loadBaseline() async {
        guard let subject = TaskReviewBaselineStore.Subject(route: route),
            let baseline = TaskReviewBaselineStore().baseline(for: subject)
        else { return }
        if baseline.head == route.evidence.range.head {
            remembered = true
        } else if baseline.runID < route.evidence.runID {
            let candidate = await RepositoryComparisonService.lastReviewRange(route, priorHead: baseline.head)
            if !Task.isCancelled { priorRange = candidate }
        }
    }

    private func remember() {
        guard complete, !showingDelta, action == nil, let subject = TaskReviewBaselineStore.Subject(route: route)
        else { return }
        actionMessage = nil
        action = Task {
            defer { action = nil }
            guard await control.isTaskReviewCurrent(route), !Task.isCancelled, complete, !showingDelta else {
                if !Task.isCancelled { actionMessage = "Refresh before remembering this revision." }
                return
            }
            let revision = TaskReviewBaselineStore.Revision(
                head: route.evidence.range.head, runID: route.evidence.runID)
            remembered = TaskReviewBaselineStore().remember(revision, for: subject)
            if !remembered { actionMessage = "The revision couldn't be saved on this Mac." }
        }
    }

    private func openSession(_ text: String?) {
        guard complete, action == nil else { return }
        actionMessage = nil
        action = Task {
            defer { action = nil }
            guard let id = await TaskReviewFeedback.open(route, staging: text, model: model, control: control) else {
                if !Task.isCancelled { actionMessage = "Couldn't verify and open the original work session." }
                return
            }
            onSessionOpened(id)
        }
    }

    private var filePicker: some View {
        DockMenu(outlined: true) {
            ForEach(files, id: \.self) { file in
                Button(file) { selected = file }
            }
        } label: {
            Text(selected.map { ($0 as NSString).lastPathComponent } ?? "Changed files").lineLimit(1)
        }
    }

    private var diffPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let error = review.error {
                    Text(error).foregroundStyle(Color.dockWarning)
                } else if let selected, let diff = review.patches[selected]?.diff {
                    Text(selected).dockFont(.body, weight: .semibold).textSelection(.enabled)
                    SharedDiffView(
                        patch: diff.text, path: selected,
                        comparison: review.comparison.map {
                            DiffComparisonIdentity.local(path: route.evidence.workspacePath, comparison: $0)
                        }, revisionNotes: review.revisionNotes
                    )
                    .environment(\.chatContextRouter, nil)
                    .environment(\.expandedReviewRouter, nil)
                    .id(selected)
                } else {
                    Text(review.loading ? "Loading submitted changes…" : "No changes in this comparison.")
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            .dockFont(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
