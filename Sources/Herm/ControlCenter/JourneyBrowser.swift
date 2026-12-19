import SwiftUI

struct JourneyBrowser: View {
    let nodes: [HermesJourneyNode]
    @State private var presented = false

    var body: some View {
        Button("Explore learning history") { presented = true }.buttonStyle(.dockCompact)
            .help("Browse memories, skills and their connections without changing them.")
            .dockSheet(isPresented: $presented) {
                JourneyTimeline(nodes: nodes, presented: $presented)
            }
    }
}

private struct JourneyTimeline: View {
    let nodes: [HermesJourneyNode]
    @Binding var presented: Bool
    @State private var search = ""
    @State private var selection: String?
    @State private var fraction = 1.0
    private var timeline: [HermesJourneyNode] {
        nodes.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
    var body: some View {
        let nodes = timeline
        let history = nodes.prefix(Int((Double(nodes.count) * fraction).rounded(.up)))
        let visible = history.reversed().filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }
        let selected = visible.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Learning history").dockFont(.body, weight: .semibold)
                Spacer()
                Button("Done") { presented = false }.buttonStyle(.dockCompact)
            }
            HStack {
                TextField("Search memories and skills", text: $search)
                Slider(value: $fraction, in: 0...1).accessibilityLabel("History cutoff")
                    .help("Drag left to hide newer entries or right to show them again. Nothing is deleted.")
                Text(history.last?.date?.formatted(date: .abbreviated, time: .omitted) ?? "No date")
            }
            ScrollViewReader { proxy in
                HStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visible) { node in
                                Button {
                                    selection = node.id
                                } label: {
                                    HStack {
                                        Circle().fill(node.id == selection ? Color.dockAccent : Color.dockMetadataText)
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading) {
                                            Text(node.label).lineLimit(1)
                                            Text("\(node.kind) · \(node.createdBy ?? "unknown source")")
                                                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                                        }
                                        Spacer()
                                        if let uses = node.useCount {
                                            Text("\(uses)×").dockFont(.metadata).accessibilityLabel(
                                                "Used \(uses) times")
                                        }
                                    }.frame(height: 48).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .help("Show connections for \(node.label)")
                                    .background(node.id == selection ? Color.dockAccentMuted : Color.clear)
                                    .accessibilityAddTraits(node.id == selection ? .isSelected : [])
                                    .id(node.id)
                            }
                        }.background(alignment: .leading) {
                            if let selected, let i = visible.firstIndex(of: selected) {
                                Path { path in
                                    for (j, node) in visible.enumerated() where selected.neighbors.contains(node.id) {
                                        path.move(to: CGPoint(x: 32, y: i * 48 + 24))
                                        path.addCurve(
                                            to: CGPoint(x: 32, y: j * 48 + 24),
                                            control1: CGPoint(x: 0, y: i * 48 + 24),
                                            control2: CGPoint(x: 0, y: j * 48 + 24))
                                    }
                                }.stroke(Color.dockAccent).offset(x: -28).allowsHitTesting(false)
                            }
                        }.padding(.leading, 30)
                    }.frame(width: 320)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        if let selected {
                            Text(selected.label).lineLimit(3).textSelection(.enabled)
                            if let date = selected.date {
                                Text(date.formatted()).foregroundStyle(Color.dockMetadataText)
                            }
                            let related = visible.filter { selected.neighbors.contains($0.id) }
                            Text("Visible connections (\(related.count))").dockFont(.body, weight: .semibold)
                            ScrollView {
                                LazyVStack(alignment: .leading) {
                                    ForEach(related) { node in
                                        Button {
                                            selection = node.id
                                            proxy.scrollTo(node.id, anchor: .center)
                                        } label: {
                                            Label(node.label, systemImage: "arrow.up.left").lineLimit(2)
                                        }.buttonStyle(.dockCompact).help(
                                            "Jump to \(node.label) and show its connections.")
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            Text(visible.isEmpty ? "No matches" : "Choose a memory or skill to see its connections.")
                                .foregroundStyle(Color.dockMetadataText)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.dockFont(.body).dockPadding(16).frame(width: 760, height: 520)
            .foregroundStyle(Color.dockPrimaryText)
            .tint(Color.dockAccent).background(Color.dockCanvas)
    }
}
