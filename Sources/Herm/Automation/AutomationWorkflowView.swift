import SwiftUI

struct AutomationWorkflowView: View {
    let item: ScheduleItem
    @State private var outline: AutomationWorkflow?
    @State private var loading = false
    @State private var latest = false
    @Environment(\.dockWorkspaceScale) private var scale
    @State private var zoom: CGFloat = 1
    @State private var selected: Step?

    private struct Step: Equatable {
        let title: String
        let value: String
        let icon: Ph
    }

    private var job: CronSummary { item.job }
    private var source: String {
        job.details.noAgent == true ? "" : (job.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var accent: Color { DockCategoryTone.automation.color }
    private var run: CronRunSummary? { item.runs.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(job.name).dockFont(.body, weight: .semibold).lineLimit(1).help(job.name)
                Spacer()
                DockSegmentedPicker(selection: $latest, options: [(false, "Plan"), (true, "Last run")])
                    .fixedSize().accessibilityLabel("Workflow view")
            }.dockPadding(14)
            Divider().overlay(Color.dockBorderLight)
            GeometryReader { geo in
                if let selected {
                    if geo.size.width >= 900 {
                        DockWorkspaceSplit(
                            leading: canvas, trailing: inspector(selected),
                            initialLeadingWidth: geo.size.width - 380,
                            minimumLeadingWidth: max(510, geo.size.width - 500 - DockLayout.paneDivider),
                            minimumTrailingWidth: 320)
                    } else {
                        inspector(selected)
                    }
                } else {
                    canvas
                }
            }
        }
        .onChange(of: latest) { selected = nil }
        .onChange(of: run) { if latest { selected = nil } }
        .task(id: source) {
            outline = nil
            selected = nil
            guard !source.isEmpty else {
                loading = false
                return
            }
            loading = true
            let result = await AutomationWorkflow.interpret(source)
            guard !Task.isCancelled else { return }
            outline = result
            loading = false
        }
    }

    private var canvas: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    VStack(spacing: 0) {
                        if latest { recordedRun } else { plan }
                    }
                    .environment(\.dockWorkspaceScale, scale * zoom)
                    .frame(width: min(660, max(420, area.size.width - 48)) * zoom)
                    .dockPadding(20)
                    .frame(minWidth: area.size.width, minHeight: max(0, area.size.height - 64))
                }
                Divider().overlay(Color.dockBorderLight)
                HStack(spacing: 8) {
                    caption
                    Spacer()
                    DockIconButton(icon: .minus, label: "Zoom out") { zoom -= 0.25 }.disabled(zoom <= 0.75)
                    Button(Double(zoom).formatted(.percent)) { zoom = 1 }.buttonStyle(.dockLink).help("Reset zoom")
                    DockIconButton(icon: .plus, label: "Zoom in") { zoom += 0.25 }.disabled(zoom >= 1.75)
                }.dockFont(.metadata).dockPadding(10)
            }
        }.background(Color.dockSurface2)
    }

    @ViewBuilder private var caption: some View {
        if latest {
            Text("Recorded data only. Individual steps aren’t tracked.")
        } else if loading {
            DockLoadingIndicator().controlSize(.small)
            Text("Reading instructions on this Mac…")
        } else if let outline, outline.fromInstructions {
            Text("From schedule instructions")
        } else if outline != nil {
            DockIcon(.flowArrow, size: 14, color: accent)
            Text("Suggested steps by " + OnDeviceAssist.attribution).help(OnDeviceAssist.generatedTextHelp)
        } else {
            Text("Schedule configuration only")
        }
    }

    @ViewBuilder private var plan: some View {
        node("Schedule · " + item.state.rawValue, CronScheduleFormatting.humanReadable(job.schedule), .clock)
        if let script = job.details.script {
            connector
            node("Script", script, .terminal)
        }
        if let outline {
            ForEach(outline.actions.indices, id: \.self) { index in
                connector
                node("Step \(index + 1)", outline.actions[index], .robot)
            }
            if !outline.condition.isEmpty {
                connector
                node("Condition", outline.condition, .gitBranch)
                fork
                HStack(alignment: .top, spacing: 20) {
                    node("Yes", outline.yes, .flowArrow)
                    node("No", outline.no, .flowArrow)
                }
                if job.delivery?.isEmpty == false { fork.rotationEffect(.degrees(180)) }
            }
        } else if !source.isEmpty || job.details.script == nil {
            connector
            node(job.details.noAgent == true ? "Action" : "Agent request", source.isEmpty ? job.name : source, .robot)
        }
        if let delivery = job.delivery, !delivery.isEmpty {
            connector
            node("Delivery", delivery, .paperPlaneTilt)
        }
    }

    @ViewBuilder private var recordedRun: some View {
        if let run {
            node("Started", run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Time not reported", .clock)
            connector
            node("Reported status", run.status.capitalized, .pulse)
            if let error = run.error, !error.isEmpty {
                connector
                node("Run error", error, .warning)
            }
            if let output = run.outputPreview, !output.isEmpty {
                connector
                node("Output preview", output, .fileText)
            }
        } else if let status = job.lastStatus {
            node("Last reported status", status.capitalized, .pulse)
            if let error = job.lastError, !error.isEmpty {
                connector
                node("Run error", error, .warning)
            }
        } else {
            Text("No run history available").dockFont(.body)
        }
    }

    private var connector: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.dockMetadataText).frame(width: 1, height: 16)
            DockIcon(.caretDown, size: 12, color: .dockMetadataText).offset(y: -6)
        }.accessibilityHidden(true)
    }

    private var fork: some View {
        GeometryReader { geo in
            let mid = geo.size.width / 2
            Path { path in
                path.move(to: CGPoint(x: mid, y: 0))
                path.addLine(to: CGPoint(x: mid, y: 16))
                path.move(to: CGPoint(x: mid / 2 - 5, y: 32))
                path.addLine(to: CGPoint(x: mid / 2 - 5, y: 16))
                path.addLine(to: CGPoint(x: mid * 1.5 + 5, y: 16))
                path.addLine(to: CGPoint(x: mid * 1.5 + 5, y: 32))
            }.stroke(Color.dockMetadataText, lineWidth: 1)
        }.frame(height: 32).accessibilityHidden(true)
    }

    private func node(_ title: String, _ value: String, _ icon: Ph) -> some View {
        let step = Step(title: title, value: value, icon: icon)
        let active = selected == step
        let tint = icon == .warning ? Color.dockDestructive : icon == .gitBranch ? Color.dockWarning : accent
        return Button {
            selected = step
        } label: {
            HStack(spacing: 12) {
                DockIcon(icon, size: 18, color: tint)
                    .frame(width: 36 * zoom, height: 36 * zoom)
                    .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: DockLayout.controlRadius))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).dockFont(.metadata, weight: .medium).foregroundStyle(tint)
                    Text(value).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText).lineLimit(3)
                }
                Spacer(minLength: 0)
                DockIcon(.caretRight, size: 12, color: .dockMetadataText)
            }
            .multilineTextAlignment(.leading).dockPadding(14)
            .frame(maxWidth: 366 * zoom, minHeight: 76 * zoom, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DockLayout.controlRadius).dockSurfaceFill(Color.dockCanvas))
            .overlay {
                RoundedRectangle(cornerRadius: DockLayout.controlRadius)
                    .strokeBorder(active ? accent : Color.dockBorderLight, lineWidth: active ? 2 : 1)
            }
        }.buttonStyle(.dockHover).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func inspector(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                DockIcon(step.icon, size: 18, color: accent)
                Text(step.title).dockFont(.pageTitle)
                Spacer()
                DockIconButton(icon: .x, label: "Close step details", hasBackground: false) { selected = nil }
            }
            Divider().overlay(Color.dockBorderLight)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(step.value).dockFont(.body).textSelection(.enabled)
                    if !latest, let outline, step.value != source {
                        if !outline.fromInstructions {
                            Text(OnDeviceAssist.generatedTextHelp).dockFont(.metadata).foregroundStyle(
                                Color.dockMetadataText)
                        }
                        Divider().overlay(Color.dockBorderLight)
                        Text("Original instructions").dockFont(.body, weight: .semibold)
                        Text(source).dockFont(.body).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.dockPadding(20).background(Color.dockCanvas)
    }
}
