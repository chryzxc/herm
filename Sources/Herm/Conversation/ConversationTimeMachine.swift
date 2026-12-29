import SwiftUI

/// Position is transcript order, not an inferred wall clock or filesystem snapshot.
struct ConversationFrame: Identifiable {
    let id: UUID
    let label: String
    let image: NSImage?
    let read: @MainActor () -> ConversationMoment
}

struct ConversationMoment {
    struct Step {
        let name: String
        let outcome: String?
        var agent: String?
        var started: [String] = []
        var reason: String?
        var failed = false

        var label: String { [name, outcome].compactMap { $0 }.joined(separator: " · ") }
    }

    let chat: String
    var agents: [String] = []
    var files: [String] = []
    var outputs: [String] = []
    var steps: [Step] = []
    var error = false

    /// A name match or adjacent event is not a dependency. Reject ambiguous launches.
    func launch(before index: Int) -> Int? {
        guard steps.indices.contains(index), let agent = steps[index].agent, !agent.isEmpty else { return nil }
        let matches = steps.indices.prefix(index).filter { steps[$0].started.contains(agent) }
        return matches.count == 1 ? matches.first : nil
    }

    func text(for track: ConversationLane) -> String {
        switch track {
        case .chat: chat
        case .agents: agents.joined(separator: ", ")
        case .tools: steps.map(\.label).joined(separator: "\n")
        case .files: files.joined(separator: "\n")
        case .outputs: outputs.joined(separator: "\n")
        }
    }

    /// Keep a clip to one identifiable event; the inspector retains every recorded value.
    func clip(for track: ConversationLane) -> String {
        switch track {
        case .chat: chat
        case .agents: agents.first ?? ""
        case .tools: (steps.first(where: \.failed) ?? steps.last)?.name ?? ""
        case .files: files.first.map { ($0 as NSString).lastPathComponent } ?? ""
        case .outputs: outputs.first ?? ""
        }
    }

    var hasFailure: Bool { error || steps.contains(where: \.failed) }
}

struct ConversationTimeMachine<TileStyle: ButtonStyle>: View {
    let frames: [ConversationFrame]
    let tileStyle: TileStyle
    let open: (UUID) -> Bool
    @State private var position: Int
    @State private var baseline: Int?
    @State private var unavailable = false
    @State private var solo: ConversationLane?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        frames: [ConversationFrame], initial: Int, comparison: Int? = nil, tileStyle: TileStyle,
        open: @escaping (UUID) -> Bool
    ) {
        self.tileStyle = tileStyle
        self.frames = frames
        self.open = open
        _position = State(initialValue: frames.indices.contains(initial) ? initial : 0)
        _baseline = State(initialValue: comparison.flatMap { frames.indices.contains($0) ? $0 : nil })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if frames.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(Color.dockAccent)
                    Text("No finished messages").fontWeight(.semibold)
                    Text("Return to the conversation and open Time Machine after a reply finishes.")
                        .foregroundStyle(Color.dockSecondaryText).multilineTextAlignment(.center)
                    Button("Back to chat") { dismiss() }.buttonStyle(.dockSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let current = frames[position].read()
                ViewThatFits(in: .horizontal) {
                    HStack {
                        transport
                        Spacer()
                        actions
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        transport
                        actions
                    }
                }
                ConversationTimeline(
                    frames: frames, position: $position, baseline: baseline, solo: $solo, tileStyle: tileStyle)
                HStack {
                    if unavailable {
                        Text("This turn is no longer loaded.").foregroundStyle(Color.dockWarning)
                    } else {
                        Text("\(frames[position].label) \(position + 1)").fontWeight(.semibold)
                        if let baseline {
                            Button("From \(baseline + 1)") { position = baseline }.buttonStyle(.dockLink)
                        }
                    }
                    Spacer()
                    if solo != nil {
                        Button("All tracks") { solo = nil }.buttonStyle(.dockLink)
                    } else if frames.count > 1 {
                        Text("Drag or use ← →").foregroundStyle(Color.dockSecondaryText)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if current.hasFailure && baseline == nil && (solo == nil || solo == .tools) {
                            ConversationFailureTrace(moment: current)
                        }
                        ConversationTracks(
                            current: current, position: position, baseline: baseline,
                            previous: baseline.map { frames[$0].read() }, solo: solo)
                        if current.hasFailure && baseline != nil && (solo == nil || solo == .tools) {
                            ConversationFailureTrace(moment: current)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.id(position).id(solo)
            }
        }
        .onChange(of: position) { _, _ in unavailable = false }
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Label("Time Machine", systemImage: "clock.arrow.circlepath").fontWeight(.semibold)
            DockToolGroup {
                DockIconButton(icon: .caretLeft, label: "Previous message") { position -= 1 }
                    .disabled(position == 0)
                Text("\(position + 1) / \(frames.count)").monospacedDigit()
                DockIconButton(icon: .caretRight, label: "Next message") { position += 1 }
                    .disabled(position == frames.count - 1)
            }
        }.fixedSize()
    }

    private var actions: some View {
        HStack {
            if frames.count > 1 {
                Button(baseline == nil ? "Compare from here" : "End comparison") {
                    baseline = baseline == nil ? position : nil
                }.buttonStyle(.dockSecondary)
            }
            Button("Go to turn") { unavailable = !open(frames[position].id) }.buttonStyle(.dockPrimary)
        }.fixedSize()
    }
}

struct ConversationTracks: View {
    let current: ConversationMoment
    let position: Int
    let baseline: Int?
    let previous: ConversationMoment?
    var solo: ConversationLane?

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            if let baseline {
                GridRow {
                    Text("Track")
                    Text("From \(baseline + 1)")
                    Text("At \(position + 1)")
                }.fontWeight(.semibold)
            }
            ForEach(solo.map { [$0] } ?? ConversationLane.allCases, id: \.self) { lane in
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text(lane.rawValue).foregroundStyle(Color.dockSecondaryText)
                    if let previous { value(previous.text(for: lane)) }
                    value(current.text(for: lane))
                }
            }
        }
    }

    private func value(_ text: String) -> some View {
        Text(verbatim: text.isEmpty ? "Not recorded" : text).foregroundStyle(
            text.isEmpty ? Color.dockSecondaryText : Color.dockPrimaryText
        )
        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

struct ConversationFailureTrace: View {
    let moment: ConversationMoment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Failure trace", systemImage: "exclamationmark.triangle.fill").fontWeight(.semibold).foregroundStyle(
                Color.dockWarning)
            if moment.error { Text("Reported error: \(moment.chat)") }
            ForEach(moment.steps.indices.filter { moment.steps[$0].failed }, id: \.self) { index in
                let step = moment.steps[index]
                Text("Step \(index + 1) · \(step.label)").fontWeight(.medium)
                if let reason = step.reason { Text("Reported: \(reason)") }
                if let agent = step.agent {
                    Text("Worker: \(agent)")
                    if let launch = moment.launch(before: index) {
                        Text("Launched by step \(launch + 1) · \(moment.steps[launch].name)")
                    }
                }
                if let earlier = moment.steps[..<index].lastIndex(where: { $0.agent == step.agent && $0.failed }) {
                    Text("Possible link: step \(earlier + 1) also failed in this context. Causation is not confirmed.")
                        .foregroundStyle(Color.dockSecondaryText)
                } else if index > 0 {
                    Text("Earlier event: \(moment.steps[index - 1].label)").foregroundStyle(Color.dockSecondaryText)
                }
            }
            Text("Possible explanations are unverified. Earlier events alone do not establish a cause.")
                .font(.caption).foregroundStyle(Color.dockSecondaryText)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.dockWarning.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}
