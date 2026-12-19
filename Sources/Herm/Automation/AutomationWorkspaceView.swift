import AppKit
import SwiftUI

struct AutomationStatusAnnouncementTracker {
    private var previousID: String?
    private var previousStatus: String?

    mutating func update(id: String?, name: String, status: String?) -> String? {
        defer {
            previousID = id
            previousStatus = status
        }
        guard let id, id == previousID, let status, status != previousStatus else { return nil }
        return "\(name): \(status)"
    }
}

private struct AutomationAnnouncementState: Equatable {
    let id: String?
    let name: String
    let status: String?
}

enum AutomationWorkspaceTab: String, CaseIterable, Identifiable {
    case history
    case details

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum AutomationWorkspaceLayout {
    static let inspectorBreakpoint: CGFloat = 1_000
    static let listWidth: CGFloat = 280

    /// Whether the run-detail panel sits beside the history instead of a sheet.
    static func usesPersistentInspector(width: CGFloat) -> Bool {
        width >= inspectorBreakpoint
    }
}

struct AutomationWorkspaceRowPresentation: Equatable {
    enum Result: Equatable {
        case paused
        case noRun
        case running
        case succeeded
        case failed
        case unknown

        var title: String {
            switch self {
            case .paused: "Paused"
            case .noRun: "No run yet"
            case .running: "Running"
            case .succeeded: "Succeeded"
            case .failed: "Failed"
            case .unknown: "Outcome unavailable"
            }
        }
    }

    let result: Result
    let detail: String?

    @MainActor static func make(job: CronSummary, latestRun: CronRunSummary?) -> Self {
        let jobResult = job.lastStatus.map { result(status: $0, error: job.lastError) }
        if let latestRun {
            let outcome = result(for: latestRun)
            if let jobResult,
                let jobDate = job.lastRunAt.flatMap(HumanDateFormatting.date),
                let runDate = latestRun.claimedAt.flatMap(HumanDateFormatting.date)
            {
                let selected = jobDate >= runDate ? jobResult : outcome
                let detail = jobDate >= runDate ? job.lastRunAt : latestRun.claimedAt
                if selected == .running { return Self(result: .running, detail: detail) }
                guard job.enabled else { return Self(result: .paused, detail: job.lastRunAt) }
                return Self(result: selected, detail: detail)
            }
            if jobResult == .running { return Self(result: .running, detail: job.lastRunAt) }
            if outcome == .running { return Self(result: .running, detail: latestRun.claimedAt) }
            guard job.enabled else { return Self(result: .paused, detail: job.lastRunAt) }
            return Self(result: outcome, detail: latestRun.claimedAt)
        }
        if jobResult == .running { return Self(result: .running, detail: job.lastRunAt) }
        guard job.enabled else { return Self(result: .paused, detail: job.lastRunAt) }
        if let jobResult, job.lastRunAt != nil {
            return Self(result: jobResult, detail: job.lastRunAt)
        }
        return Self(result: .noRun, detail: nil)
    }

    static func result(for run: CronRunSummary) -> Result {
        result(status: run.status, error: run.error)
    }

    private static func result(status: String, error: String?) -> Result {
        let status = status.lowercased()
        if ["running", "claimed", "pending"].contains(status) { return .running }
        if failed(status, error: error) { return .failed }
        return ["completed", "success", "succeeded", "ok"].contains(status) ? .succeeded : .unknown
    }

    @MainActor static func isOverdue(_ job: CronSummary, now: Date = .now) -> Bool {
        guard job.enabled, let next = job.nextRun.flatMap(HumanDateFormatting.date) else {
            return false
        }
        return next < now.addingTimeInterval(-60)
    }

    private static func failed(_ status: String, error: String?) -> Bool {
        let status = status.lowercased()
        return (error?.isEmpty == false) || status.contains("fail") || status.contains("error")
    }
}

struct AutomationSelectionView: View {
    @Environment(\.dockHostVisible) private var hostVisible
    @ObservedObject var control: ControlCenterModel
    let selectedJobID: String?
    let ownerName: String
    let back: (() -> Void)?
    let integrate: (IntegrationDestination) -> Void
    @State private var selectedRunID: String?
    @State private var isRunPanelOpen = false

    @State private var tab: AutomationWorkspaceTab = .history

    @State private var editingJob: CronSummary?
    @State private var pauseRequest: CronSummary?
    @State private var removeRequest: CronSummary?
    @State private var runRequest: CronSummary?
    @State private var isShowingRemoveConfirmation = false
    @State private var isShowingRunConfirmation = false
    @State private var announcementTracker = AutomationStatusAnnouncementTracker()

    private var selectedJob: CronSummary? {
        control.cronJobs.first { $0.id == selectedJobID }
    }

    private var announcementState: AutomationAnnouncementState {
        guard let job = selectedJob else { return .init(id: nil, name: "", status: nil) }
        let reference = control.routineReference(for: job)
        return .init(
            id: reference.id, name: job.name,
            status: control.routineFeedback(reference) ?? control.routinePresentation(reference).result.title)
    }

    private var routineProgressTaskID: String {
        let reference = selectedJob.map { control.routineReference(for: $0) }
        let active = reference.map { control.routineRunRequestIDs.contains($0.id) || $0.running } ?? false
        return "\(control.clientBindingGeneration)/\(control.routineProfileID ?? "")/\(selectedJobID ?? "")/\(active)"
    }

    /// Per-job history when loaded; otherwise whatever the capped global feed holds.
    private func runs(for job: CronSummary) -> [CronRunSummary] {
        control.cronRunsByJob[job.id] ?? control.cronRuns.filter { $0.jobID == job.id }
    }

    private func presentation(for job: CronSummary) -> AutomationWorkspaceRowPresentation {
        control.routinePresentation(control.routineReference(for: job))
    }
    var body: some View {
        GeometryReader { geo in
            let wide = AutomationWorkspaceLayout.usesPersistentInspector(width: geo.size.width)
            if let job = selectedJob {
                VStack(spacing: 0) {
                    if !isRunPanelOpen || wide {
                        if let back {
                            Button(action: back) { DockIconLabel("All automations", icon: .caretLeft) }.buttonStyle(
                                .dockLink
                            ).frame(maxWidth: .infinity, alignment: .leading).dockPadding(.horizontal, 16)
                        }
                        jobHeader(job)
                        if geo.size.height > 620 { statStrip(job).dockPadding(.horizontal, 24) }
                    }
                    if wide && isRunPanelOpen {
                        HSplitView {
                            jobPanel(job).frame(minWidth: 400, idealWidth: max(400, geo.size.width * 0.40))
                            runPanel(for: job).frame(minWidth: 420, idealWidth: geo.size.width * 0.60)
                        }
                    } else if isRunPanelOpen {
                        runPanel(for: job)
                    } else {
                        jobPanel(job)
                    }
                }
                .onChange(of: wide, initial: true) { _, expanded in isRunPanelOpen = expanded }
            }
        }
        .onAppear { if let selectedJobID { control.refreshCronRuns(jobID: selectedJobID) } }
        .dockSheet(item: $editingJob) { job in
            CronEditEditor(job: job, control: control)
        }
        .confirmationDialog(
            pauseRequest?.enabled == true ? "Pause automation?" : "Resume automation?",
            isPresented: Binding(
                get: { pauseRequest != nil }, set: { if !$0 { pauseRequest = nil } })
        ) {
            if let job = pauseRequest {
                Button(job.enabled ? "Pause" : "Resume") {
                    let reference = RoutineReference(
                        profileID: control.profileForRoutine(job), job: job,
                        run: runs(for: job).first)
                    Task {
                        await control.recoverRoutine(reference, run: false, paused: job.enabled)
                    }
                }
            }
            Button("Cancel", role: .cancel) { pauseRequest = nil }
        }
        .confirmationDialog("Remove automation?", isPresented: $isShowingRemoveConfirmation) {
            if let removeRequest {
                Button("Remove \(removeRequest.name)", role: .destructive) {
                    control.removeCron(removeRequest)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This permanently removes \(removeRequest?.name ?? "the schedule") from profile \(removeRequest.flatMap { control.profileForRoutine($0) } ?? "Launch profile")."
            )
        }
        .confirmationDialog("Run automation now?", isPresented: $isShowingRunConfirmation) {
            if let runRequest {
                Button("Run \(runRequest.name)") { control.runCronNow(runRequest) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This starts a new execution of \(runRequest?.name ?? "the routine") in profile \(runRequest.flatMap { control.profileForRoutine($0) } ?? "Launch profile"). It does not retry delivery or change the schedule."
            )
        }
        .onChange(of: announcementState, initial: true) { _, state in
            if let announcement = announcementTracker.update(id: state.id, name: state.name, status: state.status) {
                NSAccessibility.post(
                    element: NSApp.mainWindow ?? NSApp, notification: .announcementRequested,
                    userInfo: [
                        .announcement: announcement,
                        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                    ])
            }
        }
        .task(id: "\(routineProgressTaskID):\(hostVisible)") {
            guard hostVisible, let selectedJobID else { return }
            let profile = control.routineProfileID
            while !Task.isCancelled {
                guard await control.refreshRoutineProgress(jobID: selectedJobID, profileID: profile) else { return }
                let reference = control.cronJobs.first { $0.id == selectedJobID }
                    .map { control.routineReference(for: $0) }
                let active = reference.map { control.routineRunRequestIDs.contains($0.id) || $0.running } ?? false
                do { try await Task.sleep(for: .seconds(active ? 3 : 15)) } catch { return }
            }
        }
        .onChange(of: control.cronRuns) { _, _ in
            // A global history refresh (periodic, or after Run now) means new runs may exist.
            if let selectedJobID { control.refreshCronRuns(jobID: selectedJobID) }
        }
    }

    @ViewBuilder
    private func runPanel(for job: CronSummary) -> some View {
        if let run = selectedRun(for: job) {
            AutomationRunDetailPanel(
                run: run, job: job, control: control, onClose: { isRunPanelOpen = false }
            )
            .id(
                "\(control.clientBindingGeneration)/\(control.profileForRoutine(job) ?? "")/\(job.id)"
            )
        } else {
            emptyRunPanel
        }
    }

    private var emptyRunPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Run output")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockMetadataText)
                Spacer()
                Button {
                    isRunPanelOpen = false
                } label: {
                    DockIcon(.x).dockFont(.metadata, weight: .semibold).frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .foregroundStyle(Color.dockSecondaryText)
                .help("Close run output")
                .accessibilityLabel("Close run output")
            }
            .dockPadding(.horizontal, 16)
            .frame(height: 64)
            .dockPaneTint(Color.dockSurface2)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
            placeholder(
                "No run selected",
                detail: "Runs for this automation appear in History. Pick one to read its output.")
        }
    }

    private func jobPanel(_ job: CronSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                DockTabBar(
                    options: AutomationWorkspaceTab.allCases, selection: $tab, title: \.title)
                Spacer(minLength: 0)
                if !isRunPanelOpen {
                    Button {
                        isRunPanelOpen = true
                    } label: {
                        DockIconLabel("Run output", icon: .sidebarSimple)
                    }
                    .buttonStyle(.dockCompact)
                    .accessibilityLabel("Show run output")
                }

            }
            .dockPadding(.horizontal, 24)
            .dockPadding(.vertical, 7)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
            ScrollView {
                if tab == .history {
                    history(job)
                } else {
                    details(job)
                }
            }
        }
    }

    private func jobHeader(_ job: CronSummary) -> some View {
        let overdue = AutomationWorkspaceRowPresentation.isOverdue(job)
        let reference = RoutineReference(
            profileID: control.profileForRoutine(job), job: job, run: runs(for: job).first)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.name)
                        .dockFont(.pageTitle)
                        .foregroundStyle(Color.dockPrimaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        statePill(
                            job.enabled ? (overdue ? "Overdue" : "Active") : "Paused",
                            tint: !job.enabled
                                ? Color.dockMetadataText
                                : (overdue ? Color.dockWarning : Color.dockSuccess)
                        )
                        Text(ownerName).dockFont(.body, weight: .medium).lineLimit(1)
                        Text(CronScheduleFormatting.humanReadable(job.schedule))
                            .dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    DockIconButton(icon: .pencilSimple, label: "Edit automation", hasBackground: false) {
                        editingJob = job
                    }
                    .disabled(!control.cronControlAvailable)
                    .help(
                        control.cronControlAvailable
                            ? "Edit this automation"
                            : "Editing is unavailable through this Hermes gateway.")
                    Button {
                        runRequest = job
                        isShowingRunConfirmation = true
                    } label: {
                        DockIconLabel("Run now", icon: .play)
                    }
                    .buttonStyle(.dockPrimary)
                    .disabled(!control.canTriggerRoutine(reference))
                    DockMenu {
                        menuActions(for: job)
                    } label: {
                        Ph.dotsThree.image(size: 14, color: NSColor(Color.dockSecondaryText))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .fixedSize()
                    .help("More actions")
                    .accessibilityLabel("More actions for \(job.name)")
                }
                .controlSize(.small)
            }
            let feedback =
                control.routineFeedback(reference)
                ?? (control.routineActions.contains(reference.id)
                    ? "Waiting for Hermes to confirm the operation…" : nil)
            Group {
                if let feedback {
                    Text(feedback)
                        .dockFont(.body)
                        .foregroundStyle(
                            control.routineActionErrors[reference.id] != nil
                                ? Color.dockWarning : Color.dockMetadataText
                        )
                        .lineLimit(1)
                        .help(feedback)
                        .accessibilityLabel("\(job.name): \(feedback)")
                } else {
                    Color.clear.accessibilityHidden(true)
                }
            }
            .frame(height: 18, alignment: .topLeading)
        }
        .dockPadding(.horizontal, 20)
        .dockPadding(.vertical, 9)
        .dockPaneTint(Color.dockSurface2)
    }

    private func statStrip(_ job: CronSummary) -> some View {
        let overdue = AutomationWorkspaceRowPresentation.isOverdue(job)
        let result = presentation(for: job)
        let jobRuns = runs(for: job)
        let outcomes = jobRuns.map { AutomationWorkspaceRowPresentation.result(for: $0) }
        let failures = outcomes.filter { $0 == .failed }.count
        let successes = outcomes.filter { $0 == .succeeded }.count
        let knownOutcomes = successes + failures
        return HStack(spacing: 0) {
            statTile(
                "Next run",
                icon: .clock,
                value: nextRunPrimary(job, overdue: overdue),
                detail: job.enabled
                    ? job.nextRun.map(HumanDateFormatting.dateAndTime) : job.details.pausedReason,
                tint: !job.enabled
                    ? Color.dockMetadataText
                    : (overdue ? Color.dockWarning : DockCategoryTone.automation.color)
            )
            Divider().overlay(Color.dockBorderLight).dockPadding(.vertical, 12)
            statTile(
                "Last run",
                icon: .clockCounterClockwise,
                value: result.result == .unknown ? "Unknown" : result.result.title,
                detail: result.detail.map { HumanDateFormatting.relative($0) },
                tint: statusColor(result.result)
            )
            Divider().overlay(Color.dockBorderLight).dockPadding(.vertical, 12)
            statTile(
                "Success rate",
                icon: .checkCircle,
                value: knownOutcomes == 0
                    ? "Not reported"
                    : "\(Int((Double(successes) / Double(knownOutcomes) * 100).rounded()))%",
                detail: knownOutcomes == 0
                    ? "Awaiting a confirmed outcome" : "\(knownOutcomes) confirmed outcomes",
                tint: knownOutcomes == 0
                    ? Color.dockMetadataText
                    : (failures > 0 ? Color.dockWarning : Color.dockSuccess)
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .dockWell()
    }

    private func history(_ job: CronSummary) -> some View {
        let jobRuns = runs(for: job)
        let state = control.refreshState(for: control.cronRunsProjectionKey(jobID: job.id))
        let selected = isRunPanelOpen ? selectedRun(for: job)?.id : nil
        return LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Run history")
                    .dockFont(.metadata, weight: .semibold)
                Text("\(jobRuns.count)")
                    .dockFont(.machineMetadata)
                Spacer()
                Text(state?.error != nil ? "History not current" : "Outcome")
                    .dockFont(.metadata)
                    .foregroundStyle(
                        state?.error != nil ? Color.dockWarning : Color.dockMetadataText
                    )
                    .help(state?.error ?? "Reported execution status")
            }
            .foregroundStyle(Color.dockMetadataText)
            .dockPadding(.horizontal, 24)
            .dockPadding(.top, 8)
            .dockPadding(.bottom, 2)
            if jobRuns.isEmpty {
                if state?.isRefreshing == true {
                    HStack(spacing: 8) {
                        DockLoadingIndicator().controlSize(.small)
                        Text("Loading run history…")
                    }
                    .dockFont(.body)
                    .foregroundStyle(Color.dockMetadataText)
                    .dockPadding(20)
                } else if let error = state?.error {
                    callout("Run history unavailable", message: error, tint: Color.dockWarning)
                        .dockPadding(20)
                } else {
                    placeholder(
                        "No runs yet",
                        detail: "Runs appear here after the schedule fires or you run it manually.")
                }
            } else {
                AutomationRunTimeline(runs: jobRuns) { run in
                    selectedRunID = run.id
                    isRunPanelOpen = true
                }
                ForEach(jobRuns) { run in
                    runRow(run, selected: run.id == selected) {
                        selectedRunID = run.id
                        isRunPanelOpen = true
                    }
                }
            }
        }
    }

    private func runRow(_ run: CronRunSummary, selected: Bool, action: @escaping () -> Void)
        -> some View
    {
        let result = AutomationWorkspaceRowPresentation.result(for: run)
        return Button(action: action) {
            HStack(spacing: 12) {
                statusDot(result)
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Unknown time")
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(Color.dockPrimaryText)
                    Text(
                        run.claimedAt.map { HumanDateFormatting.relative($0) }
                            ?? "Start time unavailable"
                    )
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    if let error = run.error {
                        Text(error)
                            .dockFont(.machineMetadata)
                            .foregroundStyle(Color.dockDestructive)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                statePill(run.status.capitalized, tint: statusColor(result))
                DockIcon(.caretRight, size: 12, color: .dockMetadataText)
            }
            .dockPadding(.horizontal, 20)
            .dockPadding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Rectangle().dockSelectionFill(
                    selected, fallback: selected ? Color.dockAccentMuted : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func details(_ job: CronSummary) -> some View {
        let details = job.details
        return VStack(alignment: .leading, spacing: 18) {
            if let error = job.lastError, !error.isEmpty {
                callout("Last run failed", message: error, tint: Color.dockDestructive)
            }
            if let deliveryError = details.deliveryError {
                callout("Delivery failed", message: deliveryError, tint: Color.dockWarning)
            }

            if (job.prompt?.isEmpty == false) || details.script != nil {
                section("Request") {
                    if let script = details.script {
                        detailRow("Script", script, monospaced: true)
                    }
                    if let prompt = job.prompt, !prompt.isEmpty {
                        Text(prompt)
                            .dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .dockPadding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2)
                                    .dockSurfaceFill(
                                        Color.dockSurface.opacity(0.5)))
                    }
                }
            }

            section("Schedule") {
                detailRow("Cadence", CronScheduleFormatting.humanReadable(job.schedule))
                detailRow("Expression", job.schedule, monospaced: true)
                detailRow("Repeats", details.repeats.map { $0.capitalizedFirst } ?? "Not reported")
            }

            section("Configuration") {
                detailRow("Model", modelDescription(details))
                if !details.skills.isEmpty {
                    detailRow("Skills", details.skills.joined(separator: ", "))
                }
                if !details.toolsets.isEmpty {
                    detailRow("Toolsets", details.toolsets.joined(separator: ", "))
                }
                if let workdir = details.workdir { detailRow("Workdir", workdir, monospaced: true) }
                detailRow(
                    "Delivery", job.delivery?.isEmpty == false ? job.delivery! : "Not reported")
            }

            section("Identifiers") {
                detailRow("Job", job.id, monospaced: true)
                if let sessionID = job.sessionID {
                    detailRow("Session", sessionID, monospaced: true)
                }
            }
        }
        .dockPadding(20)
    }

    // MARK: Shared pieces

    private func selectedRun(for job: CronSummary) -> CronRunSummary? {
        let jobRuns = runs(for: job)
        return jobRuns.first { $0.id == selectedRunID } ?? jobRuns.first
    }

    private func nextRunPrimary(_ job: CronSummary, overdue: Bool) -> String {
        guard job.enabled else { return "Paused" }
        guard let next = job.nextRun else { return "Not reported" }
        return overdue ? "Overdue" : HumanDateFormatting.relative(next).capitalizedFirst
    }

    private func modelDescription(_ details: CronJobDetails) -> String {
        switch (details.provider, details.model) {
        case (let provider?, let model?): "\(model) · \(provider)"
        case (nil, let model?): model
        default: "Default model"
        }
    }

    private func statusDot(_ result: AutomationWorkspaceRowPresentation.Result) -> some View {
        Circle()
            .strokeBorder(statusColor(result), lineWidth: 1.5)
            .background(
                Circle().fill(result == .paused || result == .noRun ? .clear : statusColor(result))
            )
            .frame(width: 8, height: 8)
    }

    private func statePill(_ title: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(title).dockFont(.metadata, weight: .semibold)
        }
        .foregroundStyle(tint)
        .dockPadding(.horizontal, 7)
        .dockPadding(.vertical, 3)
    }

    private func statTile(_ title: String, icon: Ph, value: String, detail: String?, tint: Color)
        -> some View
    {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                DockIcon(icon, size: 12, color: tint)
                Text(title)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
            Text(value)
                .dockFont(.body, weight: .medium)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail ?? " ")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .dockPadding(.vertical, 12)
        .dockPadding(.horizontal, 10)
    }

    private func callout(_ title: String, message: String, tint: Color) -> some View {
        AutomationCallout(title: title, message: message, tint: tint)
    }

    private func detailRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        AutomationDetailRow(label: label, value: value, monospaced: monospaced)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
        -> some View
    {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(.bottom, 12)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func placeholder(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text(detail)
                .dockFont(.body)
                .foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .dockPadding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func menuActions(for job: CronSummary) -> some View {
        let reference = RoutineReference(
            profileID: control.profileForRoutine(job), job: job, run: runs(for: job).first)
        Button(
            CommandCenterPreferencesStore.shared.routinePins.contains(reference.id)
                ? "Unpin from notch" : "Pin to notch"
        ) {
            CommandCenterPreferencesStore.shared.toggleRoutinePin(reference.id)
        }
        if control.cronControlAvailable {
            Button(job.enabled ? "Pause…" : "Resume…") { pauseRequest = job }
                .disabled(
                    control.routineActions.contains(reference.id)
                        || control.unavailableRoutineActions.contains(
                            job.enabled ? "pause" : "resume")
                )
        }
        if control.routineNeedsReview(reference) {
            Button("I reviewed the run; allow another") {
                Task { await control.confirmRoutineReview(reference) }
            }.disabled(control.routineActions.contains(reference.id))
        }
        Button("Integrations…") {
            integrate(IntegrationDestination(profileID: reference.profileID))
        }
        if control.cronControlAvailable || control.capabilityAvailable("cron.runNow") {
            Button("Run now", icon: .play) {
                runRequest = job
                isShowingRunConfirmation = true
            }.disabled(!control.canTriggerRoutine(reference))
        }
        if control.cronControlAvailable {
            Button("Edit", icon: .pencilSimple) { editingJob = job }
        }
        if control.cronControlAvailable {
            Divider()
            Button("Remove", icon: .trash, role: .destructive) {
                removeRequest = job
                isShowingRemoveConfirmation = true
            }
        }
    }

    private func statusColor(_ result: AutomationWorkspaceRowPresentation.Result) -> Color {
        switch result {
        case .paused, .noRun: Color.dockMetadataText
        case .running: DockStatusTone.working.color
        case .succeeded: Color.dockSuccess
        case .failed: Color.dockDestructive
        case .unknown: Color.dockMetadataText
        }
    }
}

/// Third panel: one run's metadata plus the report Hermes recorded for it.
private struct AutomationRunDetailPanel: View {
    let run: CronRunSummary
    let job: CronSummary
    @ObservedObject var control: ControlCenterModel
    var onClose: (() -> Void)?

    @State private var report: CronReportDetail?
    @State private var loadError: String?
    @State private var isLoading = false

    private var request: CronReportRequest? { control.cronReportRequest(for: run) }

    var body: some View {
        let result = AutomationWorkspaceRowPresentation.result(for: run)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Unknown time")
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                    let tint: Color =
                        result == .failed
                        ? Color.dockDestructive
                        : (result == .running
                            ? Color.dockAccent
                            : (result == .succeeded ? Color.dockSuccess : Color.dockMetadataText))
                    HStack(spacing: 5) {
                        Circle().fill(tint).frame(width: 6, height: 6)
                        Text(run.status.capitalized).foregroundStyle(tint)
                        Text("· Run output").foregroundStyle(Color.dockMetadataText)
                    }
                    .dockFont(.metadata, weight: .medium)
                }
                Spacer(minLength: 8)
                if let output = report?.markdown ?? run.outputPreview {
                    DockCopyButton(
                        output, label: "Copy", accessibilityLabel: "Copy run output", iconSize: 13
                    )
                    .buttonStyle(.dockCompact)
                }
                if let onClose {
                    Button(action: onClose) {
                        DockIcon(.x).dockFont(.metadata, weight: .semibold).frame(
                            width: 28, height: 28
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .foregroundStyle(Color.dockSecondaryText)
                    .keyboardShortcut(.cancelAction)
                    .help("Close run output")
                    .accessibilityLabel("Close run output")
                }
            }
            .dockPadding(.horizontal, 16)
            .frame(height: 64)
            .dockPaneTint(Color.dockSurface2)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let error = run.error {
                        Color.dockBorderLight.frame(height: 0.5)
                        AutomationCallout(
                            title: "Error", message: error, tint: Color.dockDestructive
                        )
                        .dockPadding(18)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text(run.source == "cron_output" ? "Output preview" : "Output")
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockPrimaryText)
                        output
                    }
                    .dockPadding(18)
                    Divider().overlay(Color.dockBorderLight)
                    DisclosureGroup("Run details") {
                        VStack(alignment: .leading, spacing: 6) {
                            AutomationDetailRow(label: "Automation", value: job.name)
                            if let claimedAt = run.claimedAt {
                                AutomationDetailRow(
                                    label: "Started",
                                    value: HumanDateFormatting.relative(claimedAt).capitalizedFirst)
                            }
                            if let source = run.source {
                                AutomationDetailRow(label: "Source", value: source)
                            }
                            AutomationDetailRow(label: "Run ID", value: run.id, monospaced: true)
                            if let sessionID = run.sessionID {
                                AutomationDetailRow(
                                    label: "Session", value: sessionID, monospaced: true)
                            }
                        }
                        .dockPadding(.top, 12)
                    }
                    .disclosureGroupStyle(DockDisclosureGroupStyle())
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(18)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: run) { await load() }
    }

    @ViewBuilder
    private var output: some View {
        if isLoading {
            HStack(spacing: 8) {
                DockLoadingIndicator().controlSize(.small)
                Text("Loading output…")
            }
            .dockFont(.body)
            .foregroundStyle(Color.dockMetadataText)
        } else if let report {
            MarkdownMessageView(markdown: report.markdown, bodySize: 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let preview = run.outputPreview, loadError == nil {
            Text(preview)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(
                loadError
                    ?? (run.source == "cron_output"
                        ? "Hermes recorded a script-only run without a stored preview."
                        : "No transcript is linked to this execution record. Refresh run history to load Hermes-recorded sessions.")
            )
            .dockFont(.body)
            .foregroundStyle(Color.dockMetadataText)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @MainActor
    private func load() async {
        report = nil
        loadError = nil
        isLoading = false
        guard let request else { return }
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let report = try await control.cronReport(for: request)
            guard !Task.isCancelled else { return }
            self.report = report
        } catch {
            guard !Task.isCancelled else { return }
            loadError = ControlCenterModel.safeUserDiagnostic(error.localizedDescription)
        }
    }
}

private struct AutomationDetailRow: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .dockFont(size: monospaced ? 11 : 12, design: monospaced ? .monospaced : .default)
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AutomationCallout: View {
    let title: String
    let message: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(tint)
            Text(message)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(10)
        .background(
            RoundedRectangle(cornerRadius: DockLayout.controlRadius).fill(tint.opacity(0.08))
        )
        .overlay(alignment: .leading) { tint.frame(width: 2) }
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius))
    }
}

extension String {
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

struct AutomationCreationSheet: View {
    @ObservedObject var control: ControlCenterModel
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    var preferredOwner: String? = nil
    let onSuccess: (String, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var schedule = CronSchedulePreset.daily.expression ?? ""
    @State private var preset = CronSchedulePreset.daily
    @State private var prompt = ""
    @State private var configuration = CronConfigurationDraft()
    @State private var deliveryTargets: [CronDeliveryTarget] = []
    @State private var modelProviders: [CronModelProvider] = []
    @State private var blueprints: [CronBlueprint] = []
    @State private var blueprintKey = ""
    @State private var slotValues: [String: String] = [:]
    @State private var error: String?
    @State private var isSubmitting = false
    @State private var creationBindingGeneration: UInt64?
    @State private var creationProfileID: String?
    @State private var botID = ""
    @State private var initialBotID = ""

    private static let defaultModel = ""

    private var blueprint: CronBlueprint? { blueprints.first { $0.key == blueprintKey } }

    private var valid: Bool {
        blueprint != nil
            || (!schedule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var modelChoice: Binding<String> {
        Binding(
            get: {
                configuration.model.isEmpty ? Self.defaultModel : "\(configuration.provider)\n\(configuration.model)"
            },
            set: { choice in
                let parts = choice.split(separator: "\n", maxSplits: 1).map(String.init)
                configuration.provider = parts.count == 2 ? parts[0] : ""
                configuration.model = parts.count == 2 ? parts[1] : ""
            })
    }

    private var modelTitle: String { configuration.model.isEmpty ? "Default model" : configuration.model }

    private func formSection(_ title: String) -> some View {
        Text(title)
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(DockCategoryTone.automation.color)
            .accessibilityAddTraits(.isHeader)
    }

    private func menuFrame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, 10)
            .frame(minHeight: DockLayout.controlHeight)
            .background(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
                    .dockSurfaceFill(Color.dockControlSurface, stroke: Color.dockBorder, lineWidth: 0.5)
            )
    }

    var body: some View {
        DockModal(
            title: "New automation",
            subtitle: "Hermes runs this prompt on a schedule and sends the result where you choose.", width: 560
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !bots.isEmpty {
                        labeledField("Bot", hint: "The profile that owns and runs this automation") {
                            menuFrame {
                                DockMenuPicker(
                                    title: bots.first { $0.id == botID }?.name ?? "Main agent", selection: $botID
                                ) {
                                    if !bots.contains(where: \.isDefault) {
                                        DockMenuOption("Main agent", value: "default")
                                    }
                                    ForEach(bots) { DockMenuOption(bot: $0) }
                                }
                            }
                        }
                    }
                    if !blueprints.isEmpty {
                        labeledField("Start from") {
                            menuFrame {
                                DockMenuPicker(title: blueprint?.title ?? "Custom", selection: blueprintSelection) {
                                    DockMenuOption("Custom", value: "")
                                    ForEach(blueprints) { item in
                                        DockMenuOption(
                                            item.plugin.map { "\(item.title) · \($0)" } ?? item.title, value: item.key)
                                    }
                                }
                            }
                            if let description = blueprint?.description, !description.isEmpty {
                                Text(description).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            }
                        }
                    }
                    if let blueprint {
                        ForEach(blueprint.fields) { field in blueprintField(field) }
                    } else {
                        formSection("What runs")
                        labeledField("Name", hint: "Optional") {
                            DockTextField("Nightly review", text: $name).textFieldStyle(.dockGlass)
                        }
                        labeledField("Prompt") {
                            DockTextField("What should Hermes do?", text: $prompt, axis: .vertical)
                                .lineLimit(4...8)
                                .textFieldStyle(.dockGlass)
                        }
                        Divider().overlay(Color.dockBorderLight)
                        formSection("When")
                        labeledField("Frequency") {
                            menuFrame {
                                DockMenuPicker(title: preset.title, selection: presetSelection) {
                                    ForEach(CronSchedulePreset.allCases) { DockMenuOption($0.title, value: $0) }
                                }
                            }
                        }
                        if preset == .custom {
                            labeledField(
                                "Custom schedule", hint: "Cron syntax or natural language, e.g. every 2h or 0 9 * * *"
                            ) {
                                DockTextField("0 9 * * *", text: $schedule).textFieldStyle(.dockGlass)
                            }
                            ModalNote(
                                text: schedule.isEmpty
                                    ? "Enter an interval or a cron expression to preview when it runs."
                                    : "Runs \(CronScheduleFormatting.humanReadable(schedule).lowercased())",
                                icon: .clock
                            )
                            .frame(minHeight: 24, alignment: .leading)
                        } else {
                            ModalNote(
                                text: "Runs \(CronScheduleFormatting.humanReadable(schedule).lowercased())",
                                icon: .clock
                            )
                            .frame(minHeight: 24, alignment: .leading)
                        }
                        Divider().overlay(Color.dockBorderLight)
                        formSection("Where it goes")
                        labeledField("Deliver to", hint: "Choose one or more destinations") {
                            deliveryChecklist(
                                selected: configuration,
                                onToggle: { target, on in configuration.setDelivery(target, enabled: on) })
                        }
                        if !modelProviders.isEmpty {
                            labeledField("Model", hint: "Optional; blank follows the Hermes default") {
                                menuFrame {
                                    DockMenuPicker(title: modelTitle, selection: modelChoice) {
                                        DockMenuOption("Default model", value: Self.defaultModel)
                                        ForEach(modelProviders) { provider in
                                            ForEach(provider.models, id: \.self) { model in
                                                DockMenuOption(
                                                    "\(provider.name) · \(model)", value: "\(provider.slug)\n\(model)",
                                                    leading: ProviderLabel.leadingIcon(provider.slug))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if let error { ModalNote(text: error, icon: .warning, tone: .dockWarning) }
                }
                .dockPadding(2)
                .disabled(isSubmitting)
            }.frame(height: 480)
        } footer: {
            modalActions(
                primaryTitle: blueprint == nil ? "Create automation" : "Schedule it",
                pendingTitle: blueprint == nil ? "Creating…" : "Scheduling…",
                isDisabled: !valid || isSubmitting || !control.cronControlAvailable,
                isPending: isSubmitting,
                onCancel: { dismiss() }
            ) { submit() }
        }
        .interactiveDismissDisabled(isSubmitting)
        .onAppear {
            creationBindingGeneration = control.clientBindingGeneration
            creationProfileID = control.routineProfileID
            if botID.isEmpty {
                initialBotID = creationProfileID ?? bots.first(where: \.isDefault)?.id ?? "default"
                botID = preferredOwner ?? initialBotID
            }
        }
        .task(id: botID) {
            let profile = botID == initialBotID || botID.isEmpty ? control.routineProfileID : botID
            guard !botID.isEmpty else { return }
            // Destinations, models and blueprint slots belong to the chosen owner.
            configuration = CronConfigurationDraft()
            blueprintKey = ""
            slotValues = [:]
            blueprints = []
            deliveryTargets = []
            modelProviders = []
            let templates = await control.cronBlueprints(profileID: profile)
            guard !Task.isCancelled else { return }
            blueprints = templates
            let targets = await control.cronDeliveryTargets(profileID: profile)
            guard !Task.isCancelled else { return }
            deliveryTargets = targets
            let providers = await control.cronModelProviders(profileID: profile)
            guard !Task.isCancelled else { return }
            modelProviders = providers
        }
    }

    /// Picking a blueprint seeds every slot with its default; Custom returns to the manual form.
    private var blueprintSelection: Binding<String> {
        Binding(
            get: { blueprintKey },
            set: { key in
                blueprintKey = key
                slotValues = blueprints.first { $0.key == key }?.initialValues ?? [:]
                error = nil
            })
    }

    @ViewBuilder
    private func blueprintField(_ field: CronBlueprintField) -> some View {
        let value = Binding(
            get: { slotValues[field.name] ?? "" }, set: { slotValues[field.name] = $0 })
        labeledField(field.label, hint: field.kind == .text || field.isDelivery ? nil : field.help) {
            if field.isDelivery {
                deliveryChecklist(
                    selected: CronConfigurationDraft(delivery: slotValues[field.name] ?? "local"),
                    onToggle: { target, on in
                        var draft = CronConfigurationDraft(delivery: slotValues[field.name] ?? "local")
                        draft.setDelivery(target, enabled: on)
                        slotValues[field.name] = draft.delivery
                    })
            } else if field.kind == .enum || field.kind == .weekdays {
                menuFrame {
                    DockMenuPicker(title: value.wrappedValue.isEmpty ? "Choose…" : value.wrappedValue, selection: value)
                    {
                        ForEach(field.options, id: \.self) { DockMenuOption($0, value: $0) }
                    }
                }
            } else if field.kind == .time {
                DockTimePicker(time: timeBinding(value))
            } else {
                DockTextField(field.help.isEmpty ? field.label : field.help, text: value).textFieldStyle(.dockGlass)
            }
        }
    }

    /// Hermes time slots are `HH:mm` strings.
    private func timeBinding(_ value: Binding<String>) -> Binding<Date> {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm"
        return Binding(
            get: { format.date(from: value.wrappedValue) ?? format.date(from: "09:00") ?? Date() },
            set: { value.wrappedValue = format.string(from: $0) })
    }

    /// Bot Chat targets are named "Bot Chat (<profile>)"; other destinations have no Bot.
    private func bot(for target: CronDeliveryTarget) -> BotSummary? {
        guard target.name.hasPrefix("Bot Chat (") else { return nil }
        let profile = target.name.dropFirst("Bot Chat (".count).dropLast()
        return bots.first { $0.id == profile }
    }

    private func deliveryChecklist(selected: CronConfigurationDraft, onToggle: @escaping (String, Bool) -> Void)
        -> some View
    {
        let known = Set(deliveryTargets.map(\.id))
        let local =
            deliveryTargets.contains { $0.id == "local" }
            ? [] : [CronDeliveryTarget(id: "local", name: "Local", homeTargetSet: true)]
        let options =
            local + deliveryTargets
            + selected.deliveryTargets.filter { $0 != "local" && !known.contains($0) }.map {
                CronDeliveryTarget(id: $0, name: $0, homeTargetSet: true)
            }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(options) { target in
                Toggle(
                    isOn: Binding(
                        get: { selected.deliveryTargets.contains(target.id) }, set: { onToggle(target.id, $0) })
                ) {
                    HStack(spacing: 8) {
                        if let bot = bot(for: target) {
                            BotAvatarView(bot: bot, imageData: avatarImages[bot.id], size: 20, animated: false)
                        }
                        Text(target.title)
                    }
                }.toggleStyle(.dockCheckbox)
            }
        }
    }

    /// Choosing a preset writes its expression; Custom keeps what was typed unless it was a preset's expression.
    private var presetSelection: Binding<CronSchedulePreset> {
        Binding(
            get: { preset },
            set: { next in
                if let expression = next.expression {
                    schedule = expression
                } else if CronSchedulePreset.allCases.contains(where: { $0.expression == schedule }) {
                    schedule = ""
                }
                preset = next
                error = nil
            })
    }

    private func submit() {
        guard !isSubmitting else { return }
        guard creationBindingGeneration == control.clientBindingGeneration,
            creationProfileID == control.routineProfileID
        else {
            error =
                "The Hermes connection or profile changed. Close this form and create the automation in the intended profile."
            return
        }
        let submittedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        isSubmitting = true
        error = nil
        Task {
            let targetProfile = botID == initialBotID || botID.isEmpty ? nil : botID
            let succeeded: Bool
            if let blueprint {
                succeeded = await control.createCronFromBlueprint(
                    blueprint, values: slotValues, profileID: targetProfile)
            } else {
                succeeded = await control.createCron(
                    name: submittedName, schedule: schedule, prompt: prompt,
                    configuration: configuration, profileID: targetProfile)
            }
            await MainActor.run {
                isSubmitting = false
                if succeeded {
                    if creationBindingGeneration == control.clientBindingGeneration,
                        creationProfileID == control.routineProfileID,
                        let createdID = control.lastCreatedCronJobID
                    {
                        onSuccess(createdID, targetProfile ?? creationProfileID)
                    }
                    dismiss()
                } else {
                    error =
                        (control.lastError?.replacingOccurrences(
                            of: #"^\d+:\s*"#, with: "", options: .regularExpression))
                        ?? "Hermes could not create this automation."
                }
            }
        }
    }
}
