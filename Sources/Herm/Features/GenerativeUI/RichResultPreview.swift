import SwiftUI

/// An inert snapshot for a single deliberate result read. Never retain a document's source,
/// commands, HTML or host bindings. The ordinary excerpt remains the copy/compare source.
struct RichResultPreview: Equatable, Sendable {
    let title: String
    let caption: String
    let dataset: RichDataset
    let chart: RichDatasetChart?

    static let byteLimit = 65_536

    static func make(_ document: RichDocument) -> Self? {
        for segment in document.segments {
            guard case .surface(let surface, let source) = segment, surface.kind == .native,
                surface.title.utf8.count <= 256,
                source.utf8.count <= byteLimit, let blocks = surface.blocks
            else { continue }
            // When the same dataset has both presentations, start with its chart.
            let index = blocks.firstIndex { $0.type == .chart } ?? blocks.firstIndex { $0.type == .table }
            guard let index else { continue }
            let block = blocks[index]
            let data: RichDataset
            let configuration: RichDatasetChart?
            switch block.payload {
            case .chart(let config):
                guard let dataset = surface.datasets?.first(where: { $0.id == config.dataset }) else { continue }
                data = dataset
                configuration = config
            case .table(let reference):
                guard let dataset = surface.datasets?.first(where: { $0.id == reference.dataset }) else { continue }
                data = dataset
                configuration = nil
            case .none:
                if let points = block.points, block.type == .chart, let style = block.style {
                    data = .legacyChart(id: surface.id, points: points)
                    configuration = .init(dataset: data.id, label: "label", series: ["value"], style: style)
                } else if let columns = block.columns, let rows = block.rows, block.type == .table {
                    data = .displayTable(id: surface.id, columns: columns, rows: rows)
                    configuration = nil
                } else {
                    continue
                }
            default: continue
            }
            guard !data.rows.isEmpty,
                data.columns.allSatisfy({ $0.title.utf8.count <= 256 && ($0.unit?.utf8.count ?? 0) <= 64 }),
                data.rows.allSatisfy({ $0.values.allSatisfy { $0.utf8.count <= 512 } })
            else { continue }
            // Preserve prose, provenance and unrelated blocks without printing the same rows twice.
            let caption = document.plainText { candidate in
                guard candidate.id == surface.id else { return candidate.plainText }
                var summary = candidate
                summary.blocks?.remove(at: index)
                if block.payload != nil {
                    summary.datasets?.removeAll { $0.id == data.id }
                    summary.blocks?.removeAll {
                        if case .table(let table) = $0.payload { return table.dataset == data.id }
                        return false
                    }
                }
                return summary.plainText(includingTitle: false)
            }
            guard caption.utf8.count <= 12_000 else { return nil }
            return Self(
                title: surface.title, caption: caption, dataset: data,
                chart: configuration.flatMap { chart in
                    // Dense plots or repeated labels would hide values or select the wrong row.
                    // Row-based visualizations need more height than the compact plot slot.
                    guard RichMatrixPlot.Style(rawValue: chart.style) == nil,
                        data.rows.count <= 48, chart.series.count <= 4, data.rows.count * chart.series.count <= 64,
                        let label = data.columns.firstIndex(where: { $0.id == chart.label }),
                        RichIdentity.unique(data.rows.map { $0.values[label] })
                    else { return nil }
                    return chart
                })
        }
        return nil
    }

    func detail(at index: Int) -> String {
        guard let chart, dataset.rows.indices.contains(index) else { return "" }
        let row = dataset.rows[index]
        return ([chart.label] + chart.series).compactMap { id -> String? in
            guard let column = dataset.columns.firstIndex(where: { $0.id == id }) else { return nil }
            let definition = dataset.columns[column]
            let value = row.values[column] + (definition.unit.map { " " + $0 } ?? "")
            return id == chart.label ? value : "\(definition.title) \(value)"
        }.joined(separator: " · ")
    }

    func destination(from row: Int, paging: Bool, forward: Bool) -> Int? {
        let rows = dataset.rows.indices
        guard rows.contains(row) else { return nil }
        let step = paging ? RichVoicePreview.rowsPerPage : 1
        let next = (row / step + (forward ? 1 : -1)) * step
        return rows.contains(next) ? next : nil
    }
}

struct RichResultPreviewView: View {
    let preview: RichResultPreview
    @State private var table = false
    @State private var row = 0

    var body: some View {
        let rows = preview.dataset.rows
        let paging = table || preview.chart == nil
        let page = row / RichVoicePreview.rowsPerPage
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            HStack(spacing: DockSpacing.control) {
                Text(verbatim: preview.title)
                    .dockFont(.body, weight: .semibold).lineLimit(2).help(preview.title)
                Spacer(minLength: 0)
                Group {
                    if preview.chart != nil {
                        DockSegmentedPicker(selection: $table, options: [(false, "Chart"), (true, "Table")])
                    }
                    if rows.count > (paging ? RichVoicePreview.rowsPerPage : 1) {
                        let previous = preview.destination(from: row, paging: paging, forward: false)
                        let next = preview.destination(from: row, paging: paging, forward: true)
                        DockToolGroup {
                            DockIconButton(icon: .caretLeft, label: paging ? "Previous rows" : "Previous point") {
                                if let previous { row = previous }
                            }
                            .disabled(previous == nil)
                            DockIconButton(icon: .caretRight, label: paging ? "Next rows" : "Next point") {
                                if let next { row = next }
                            }
                            .disabled(next == nil)
                        }
                    }
                }.fixedSize()
            }
            if let chart = preview.chart, !table {
                RichDatasetPlot(
                    dataset: preview.dataset, configuration: chart,
                    selectedID: Binding(
                        get: { rows.indices.contains(row) ? rows[row].id : "" },
                        set: { id in
                            if let index = rows.firstIndex(where: { $0.id == id }), index != row { row = index }
                        }
                    ), compact: true)
                Text(verbatim: preview.detail(at: row))
                    .dockFont(.body).monospacedDigit().textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                RichTableGrid(
                    dataset: preview.dataset, query: .constant(""), sortColumn: .constant(nil),
                    descending: .constant(false), compactRows: true
                )
                .environment(\.richVoicePosition, .init(page: page, row: preview.chart == nil ? nil : row))
            }
        }
        .environment(\.richGlance, true)
    }
}
