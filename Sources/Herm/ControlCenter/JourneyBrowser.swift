import SwiftUI

struct JourneyBrowser: View {
    @ObservedObject var control: ControlCenterModel
    @State private var presented = false

    var body: some View {
        Button("Explore learning history") { presented = true }.buttonStyle(.dockCompact)
            .dockSheet(isPresented: $presented) {
                JourneyTimeline(control: control, generation: control.clientBindingGeneration, presented: $presented)
            }
    }
}

private struct JourneyTimeline: View {
    @ObservedObject var control: ControlCenterModel
    let generation: UInt64
    @Binding var presented: Bool
    @State private var search = ""
    @State private var selection: String?
    @State private var fraction = 1.0
    @State private var original: String?
    @State private var draft = ""
    @State private var status = ""
    @State private var deleting = false
    @State private var busy = false
    @State private var owner: UUID?

    private var timeline: [HermesJourneyNode] {
        control.journeyNodes.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }
    private var dirty: Bool { original.map { $0 != draft } ?? false }

    var body: some View {
        let nodes = timeline
        let history = nodes.prefix(Int((Double(nodes.count) * fraction).rounded(.up)))
        let visible = history.reversed().filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }
        let selected = visible.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Learning history").dockFont(.body, weight: .semibold)
                Spacer()
                Button("Done") { presented = false }.disabled(busy || dirty)
            }
            HStack {
                TextField("Search memories and skills", text: $search)
                Slider(value: $fraction, in: 0...1).accessibilityLabel("History cutoff")
                Text(history.last?.date?.formatted(date: .abbreviated, time: .omitted) ?? "No date")
            }.disabled(busy || dirty)
            HStack(alignment: .top) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible) { node in
                            Button {
                                selection = node.id
                                original = nil
                                status = ""
                            } label: {
                                HStack {
                                    Circle().fill(node.id == selection ? Color.accentColor : Color.dockMetadataText)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading) {
                                        Text(node.label).lineLimit(1)
                                        Text("\(node.kind) · \(node.createdBy ?? "unknown source") · used \(node.useCount ?? 0)×")
                                            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                                    }
                                    Spacer()
                                }.frame(height: 48).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.background(alignment: .leading) {
                        if let selected, let i = visible.firstIndex(of: selected) {
                            Path { path in
                                for (j, node) in visible.enumerated() where selected.neighbors.contains(node.id) {
                                    path.move(to: CGPoint(x: 32, y: i * 48 + 24))
                                    path.addCurve(to: CGPoint(x: 32, y: j * 48 + 24),
                                        control1: CGPoint(x: 0, y: i * 48 + 24), control2: CGPoint(x: 0, y: j * 48 + 24))
                                }
                            }.stroke(Color.accentColor).offset(x: -28).allowsHitTesting(false)
                        }
                    }.padding(.leading, 30)
                }.frame(width: 300).disabled(busy || dirty)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if let selected {
                        Text(selected.label).lineLimit(3).textSelection(.enabled)
                        Text("\(selected.neighbors.count) connections · \(selected.date?.formatted() ?? "Undated")")
                            .foregroundStyle(Color.dockMetadataText)
                        if let original {
                            TextEditor(text: $draft).disabled(busy)
                            HStack {
                                Button("Save") { mutate(selected, remove: false) }.disabled(!dirty || draft.isEmpty)
                                Button("Discard") { draft = original }.disabled(!dirty)
                                Spacer()
                                Button(selected.kind == "skill" ? "Archive" : "Delete", role: .destructive) { deleting = true }
                                    .disabled(dirty)
                            }.disabled(busy)
                        }
                    } else { Text(visible.isEmpty ? "No matches" : "Choose a memory or skill to see its connections.") }
                    if busy { ProgressView().controlSize(.small) }
                    Text(status).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: selected?.id) {
                original = nil
                guard let selected else { return }
                owner = control.dockModel?.gateway?.connectionIdentity
                do {
                    let value = try await detail(selected)
                    try Task.checkCancellation()
                    original = value
                    draft = value
                    status = ""
                } catch { if !Task.isCancelled { status = "Details unavailable from this local gateway." } }
            }
            .confirmationDialog("Remove this item?", isPresented: $deleting, titleVisibility: .visible) {
                if let selected {
                    Button(selected.kind == "skill" ? "Archive skill" : "Delete memory", role: .destructive) {
                        mutate(selected, remove: true)
                    }
                }
            } message: { Text(selected?.label ?? "") }
        }.dockFont(.body).dockPadding(16).frame(width: 760, height: 520)
            .interactiveDismissDisabled(dirty || busy)
    }

    private func gateway() throws -> HermesGateway {
        guard generation == control.clientBindingGeneration, let gateway = control.dockModel?.gateway,
            gateway.isLocal, let owner, gateway.isCurrentConnection(owner) else { throw CancellationError() }
        return gateway
    }

    private func detail(_ node: HermesJourneyNode) async throws -> String {
        if node.kind == "memory" {
            return try await HermesWorkflowRPC(client: gateway(), profileID: nil).memoryDetail(node.id)
        }
        guard node.kind == "skill", !node.id.hasPrefix("memory:"), !node.id.isEmpty else { throw CancellationError() }
        let value = try await gateway().request("learning.detail", params: ["id": node.id])
        guard value["ok"] as? Bool == true, value["id"] as? String == node.id,
            value["kind"] as? String == "skill", let content = value["content"] as? String else { throw CancellationError() }
        return content
    }

    private func mutate(_ node: HermesJourneyNode, remove: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                guard try await detail(node) == original else { status = "Item changed. Reopen before saving."; return }
                if node.kind == "memory" {
                    try await HermesWorkflowRPC(client: gateway(), profileID: nil).correctMemory(node.id, content: remove ? nil : draft)
                } else {
                    var params = ["id": node.id]
                    if !remove { params["content"] = draft }
                    let reply = try await gateway().request(remove ? "learning.delete" : "learning.edit", params: params)
                    guard reply["ok"] as? Bool == true else { throw CancellationError() }
                }
                _ = try gateway()
                control.refreshReadOnlyHealth()
                if remove { selection = nil; original = nil; status = "Removed." }
                else { original = draft; status = "Saved." }
            } catch { status = "Change not confirmed. Reopen to check the current content." }
        }
    }
}
