import SwiftUI

struct TerminalReviewSummary: View {
    let block: TerminalCommandBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: block.command).fontWeight(.semibold)
                Spacer(minLength: 8)
                Text(block.status).foregroundStyle(Color.dockSecondaryText)
            }
            if !block.output.isEmpty {
                Text(verbatim: String(block.output.suffix(1200)))
                    .lineLimit(6).truncationMode(.head).textSelection(.enabled)
            }
        }
        .font(.system(size: 12, design: .monospaced))
    }
}

struct TerminalEnvironmentSummary: View {
    let entries: [(String, String, String)]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                GridRow {
                    Text(entry.0).foregroundStyle(Color.dockSecondaryText)
                    Text(verbatim: entry.1)
                    Text(verbatim: entry.2)
                }.fontWeight(entry.1 == entry.2 ? .regular : .semibold)
            }
        }.font(.system(size: 12)).textSelection(.enabled)
    }
}
