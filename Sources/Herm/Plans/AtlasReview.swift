import SwiftUI

struct AtlasAnswers: View {
    let model: DockModel
    let session: HermesSession
    let select: (AtlasAnswer) -> Void
    @State private var offset: Int?
    @State private var answers: [AtlasAnswer] = []
    @State private var status = ""
    @State private var advance: Int?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading) {
            if offset == nil {
                Button("Browse answers") { offset = 0 }.buttonStyle(.dockSecondary)
            } else {
                Button("Hide answers") {
                    offset = nil
                    answers = []
                    status = ""
                }.buttonStyle(.dockSecondary)
                if !status.isEmpty { Text(status) }
                if !answers.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(answers) { answer in
                                Button("#\(answer.id)  \(String(answer.text.prefix(110)))") { select(answer) }
                                    .buttonStyle(.dockLink).lineLimit(3)
                            }
                        }
                    }.frame(height: 140)
                }
                if let advance, !loading {
                    Button("Older answers") { offset = (offset ?? 0) + advance }.buttonStyle(.dockSecondary)
                }
            }
        }
        .task(id: offset) {
            guard let offset else { return }
            loading = true
            status = "Reading messages…"
            do {
                let response = try await model.artifactMessages(for: session, offset: offset)
                let result = try await AtlasAnswer.page(response)
                guard !Task.isCancelled else { return }
                answers = result.answers
                advance = result.advance
                status = answers.isEmpty ? "No stored text answers on this page." : ""
            } catch {
                guard !Task.isCancelled else { return }
                answers = []
                advance = nil
                status = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            loading = false
        }
    }
}

struct AtlasBranchMessage: View {
    let model: DockModel
    let session: HermesSession
    let row: Int
    let select: (AtlasAnswer) -> Void
    @State private var loading = false
    @State private var status = ""
    @State private var offset = 0

    var body: some View {
        VStack(alignment: .leading) {
            Button(loading ? "Cancel lookup" : "Find branch message #\(row)") { loading.toggle() }
                .buttonStyle(.dockSecondary)
            if !status.isEmpty { Text(status) }
        }
        .task(id: loading) {
            guard loading else { return }
            status = ""
            do {
                for _ in 0..<5 {
                    try Task.checkCancellation()
                    let response = try await model.artifactMessages(for: session, offset: offset)
                    let page = try await AtlasAnswer.page(response)
                    try Task.checkCancellation()
                    if let answer = page.answers.first(where: { $0.id == row }) {
                        select(answer)
                        loading = false
                        return
                    }
                    guard let advance = page.advance else {
                        status = "Original message unavailable."
                        offset = 0
                        loading = false
                        return
                    }
                    offset += advance
                }
                status = "Not in these pages. Find again to check earlier messages."
            } catch {
                guard !Task.isCancelled else { return }
                status = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            loading = false
        }
    }
}

struct AtlasReviewState {
    var layout = AtlasLayout.columns
    var fraction: CGFloat = 0.5
    var zoom: CGFloat = 1
    var note = ""
    var pins: [AtlasPin] = []
    var heights: [UUID: CGFloat] = [:]
    var notes: String {
        ([layout.rawValue] + pins.map(\.description)).joined(separator: "\n")
    }
}

extension AtlasWorkspace {
    @ViewBuilder var comparison: some View {
        if selected.count == 2 {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal) {
                    HStack {
                        DockTabBar(options: AtlasLayout.allCases, selection: $review.layout, title: { $0.rawValue })
                            .disabled(!review.pins.isEmpty)
                        if review.layout != .columns {
                            DockSlider(
                                value: Binding(
                                    get: { Double(review.fraction) }, set: { review.fraction = CGFloat($0) }),
                                range: 0...1
                            ).frame(width: 110)
                                .accessibilityLabel("Second layer")
                        }
                        DockSlider(
                            value: Binding(get: { Double(review.zoom) }, set: { review.zoom = CGFloat($0) }),
                            range: 1...3
                        ).frame(width: 90).accessibilityLabel("Shared zoom")
                        Button("Draft revision") { prepareDraft(revision: true) }.buttonStyle(.dockPrimary)
                    }
                }
                TextField("Shared criteria", text: $criteria).textFieldStyle(.dockGlass)
                HStack {
                    TextField("Describe a difference, then click the comparison to pin it", text: $review.note)
                        .textFieldStyle(.dockGlass)
                    Button("Pin at center") { mark(CGPoint(x: 0.5, y: 0.5)) }.buttonStyle(.dockSecondary)
                        .disabled(review.note.isEmpty)
                }
                Text("1. \(selected[0].title)    2. \(selected[1].title)").lineLimit(2)
                GeometryReader { geometry in
                    ScrollView([.horizontal, .vertical]) {
                        let width = max(geometry.size.width, 560)
                        let height = max(geometry.size.height, 460, review.heights.values.max() ?? 0)
                        AtlasComparison(layout: review.layout, fraction: review.fraction, pins: review.pins) {
                            layer(selected[0])
                        } second: {
                            layer(selected[1])
                        } mark: {
                            mark($0)
                        }
                        .frame(width: width, height: height)
                        .scaleEffect(review.zoom, anchor: .topLeading)
                        .frame(width: width * review.zoom, height: height * review.zoom, alignment: .topLeading)
                    }
                }
                if !review.pins.isEmpty {
                    ScrollView {
                        ForEach(Array(review.pins.enumerated()), id: \.element.id) { index, pin in
                            HStack {
                                Text("\(index + 1). \(pin.description)")
                                Spacer()
                                Button("Remove pin") { review.pins.removeAll { $0.id == pin.id } }.buttonStyle(
                                    .dockSecondary)
                            }
                        }
                    }.frame(maxHeight: 108)
                }
            }.padding(12)
        } else {
            DockEmptyState(
                title: "Select two cards", detail: "Choose them on the map or shelf to compare them in order."
            )
            .dockPadding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func mark(_ point: CGPoint) {
        guard !review.note.isEmpty else { return }
        review.pins.append(AtlasPin(point: point, note: review.note))
        review.note = ""
    }

    @ViewBuilder private func layer(_ card: ArtifactAtlas.Card) -> some View {
        Group {
            if let record = sources.outputs[card.id], record.kind == .image {
                AtlasPreview(record: record, model: model)
            } else {
                Group {
                    if let record = sources.outputs[card.id] {
                        AtlasPreview(record: record, model: model)
                    } else {
                        Text(card.excerpt.isEmpty ? card.title : card.excerpt)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { height in
                    review.heights[card.id] = height
                }
            }
        }.id(card.id).allowsHitTesting(false).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.dockCanvas)
    }
}
