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

    var tracks: [String] {
        [
            chat, agents.joined(separator: ", "), steps.map(\.label).joined(separator: "\n"),
            files.joined(separator: "\n"), outputs.joined(separator: "\n"),
        ]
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
            Label("Time Machine", systemImage: "clock.arrow.circlepath").font(.headline)
            if frames.isEmpty {
                Text("No finished messages loaded.")
            } else {
                let current = frames[position].read()
                HStack {
                    Text("Message \(position + 1) of \(frames.count)").monospacedDigit()
                    Spacer()
                    if frames.count > 1 {
                        Button(baseline == nil ? "Compare from here" : "End comparison") {
                            baseline = baseline == nil ? position : nil
                        }
                    }
                    Button("Go to turn") { unavailable = !open(frames[position].id) }
                }
                if unavailable { Text("This turn is no longer loaded.") }
                filmstrip
                if frames.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(position) }, set: { position = Int($0.rounded()) }
                        ), in: 0...Double(frames.count - 1), step: 1
                    )
                    .accessibilityLabel("Recorded message").accessibilityValue("\(position + 1) of \(frames.count)")
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ConversationTracks(
                            current: current, position: position, baseline: baseline,
                            previous: baseline.map { frames[$0].read() })
                        if current.hasFailure { ConversationFailureTrace(moment: current) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.id(position)
            }
        }
        .onChange(of: position) { _, _ in unavailable = false }
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(frames.indices, id: \.self) { index in
                        let frame = frames[index]
                        let moment = frame.read()
                        Button {
                            position = index
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(
                                        systemName: moment.hasFailure
                                            ? "exclamationmark.triangle.fill"
                                            : (index == baseline ? "flag.fill" : "bubble.left")
                                    )
                                    .foregroundStyle(moment.hasFailure ? Color.dockWarning : Color.dockSecondaryText)
                                    Text("\(index + 1)  \(frame.label)")
                                        .fontWeight(position == index ? .semibold : .regular).lineLimit(1)
                                }
                                if let image = frame.image {
                                    Image(nsImage: image).resizable().scaledToFit().frame(height: 36)
                                } else {
                                    Text(verbatim: moment.outputs.first ?? moment.steps.last?.label ?? moment.chat)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                            }.frame(width: 122, height: 54, alignment: .topLeading).padding(8)
                                .background(
                                    (position == index ? Color.dockAccent : Color.dockSecondaryText).opacity(
                                        position == index ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 8)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(
                                        position == index
                                            ? Color.dockAccent
                                            : Color.dockSecondaryText.opacity(index == baseline ? 0.7 : 0.2),
                                        style: StrokeStyle(
                                            lineWidth: 1.5, dash: index == baseline && index != position ? [4, 3] : []))
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(tileStyle)
                        .accessibilityLabel("Message \(index + 1), \(frame.label), \(moment.chat)")
                        .accessibilityAddTraits(position == index ? .isSelected : [])
                        .id(index)
                    }
                }
            }
            .frame(height: 84)
            .onChange(of: position, initial: true) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }
}

struct ConversationTracks: View {
    let current: ConversationMoment
    let position: Int
    let baseline: Int?
    let previous: ConversationMoment?
    private let labels = ["Chat", "Agents", "Tools", "Files", "Outputs"]

    var body: some View {
        let values = current.tracks
        let earlier = previous?.tracks
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            if let baseline {
                GridRow {
                    Text("Track")
                    Text("From \(baseline + 1)")
                    Text("At \(position + 1)")
                }.fontWeight(.semibold)
            }
            ForEach(labels.indices, id: \.self) { index in
                GridRow {
                    Label(
                        labels[index],
                        systemImage: ["bubble.left", "person.2", "wrench", "folder", "doc.richtext"][index]
                    ).foregroundStyle(Color.dockSecondaryText)
                    if let earlier { value(earlier[index]) }
                    value(values[index])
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
