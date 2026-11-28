import AppKit
import Foundation

struct MarkdownPreparedTable: Sendable {
    let rows: [[AttributedString]]
    let columns: Int
    let hasHeader: Bool

    nonisolated static func prepare(_ markdown: String) -> Self? {
        var rows: [[AttributedString]] = []
        var hasHeader = false
        for line in markdown.split(separator: "\n") {
            guard !Task.isCancelled else { return nil }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let cells = MarkdownTableSyntax.tableCells(trimmed)
            if MarkdownTableSyntax.isSeparatorRow(cells) {
                if rows.count == 1 { hasHeader = true }
            } else {
                rows.append(cells.map { $0.isEmpty ? AttributedString(" ") : MarkdownInlineParser.parse($0) })
            }
        }
        return Self(rows: rows, columns: max(1, rows.map(\.count).max() ?? 1), hasHeader: hasHeader)
    }
}

@MainActor
final class NativeMarkdownTableStyler {
    private let prepared: MarkdownPreparedTable
    private let palette: NativeMarkdownPalette
    private let table = NSTextTable()
    private let result = NSMutableAttributedString()
    private let bodyFont: NSFont
    private let headerFont: NSFont
    private(set) var cursor = 0
    var isFinished: Bool { cursor >= prepared.rows.count * prepared.columns }

    init(_ prepared: MarkdownPreparedTable, palette: NativeMarkdownPalette) {
        self.prepared = prepared
        self.palette = palette
        bodyFont = DockSkinPresentation.nativeFont(size: palette.bodySize)
        headerFont = DockSkinPresentation.nativeFont(size: palette.bodySize, weight: .semibold)
        table.numberOfColumns = prepared.columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.setContentWidth(100, type: .percentageValueType)
    }

    func advance() {
        let start = DispatchTime.now().uptimeNanoseconds
        let limit = min(cursor + 12, prepared.rows.count * prepared.columns)
        while cursor < limit {
            let row = cursor / prepared.columns
            let column = cursor % prepared.columns
            let header = prepared.hasHeader && row == 0
            let block = NSTextTableBlock(
                table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
            block.setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
            block.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .maxY)
            block.setBorderColor(palette.border)
            if header { block.backgroundColor = palette.surface }
            let style = NSMutableParagraphStyle()
            style.textBlocks = [block]
            let value = column < prepared.rows[row].count ? prepared.rows[row][column] : AttributedString(" ")
            let font = header ? headerFont : bodyFont
            result.append(
                NativeMarkdownAttributedTextBuilder.inline(
                    value, font: font, color: palette.primary, palette: palette, style: style))
            result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
            cursor += 1
            if DispatchTime.now().uptimeNanoseconds - start >= 2_000_000 { break }
        }
    }

    func output() -> NativeMarkdownAttributedTextBuilder.Output {
        precondition(isFinished)
        let copy = NSMutableAttributedString(attributedString: result)
        if copy.length > 0 { copy.deleteCharacters(in: NSRange(location: copy.length - 1, length: 1)) }
        return .init(string: copy, quoteRanges: [])
    }
}
