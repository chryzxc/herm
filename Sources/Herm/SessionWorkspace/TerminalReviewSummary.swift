import SwiftUI

struct TerminalReviewSummary: View {
    let block: TerminalCommandBlock
    var preparePin: ((String) -> Void)?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var marker: (icon: Ph, ink: Color) {
        switch block.outcome {
        case .checking: (.pulse, .dockInfo)
        case .exit(0): (.checkCircle, .dockSuccess)
        case .exit: (.warningCircle, .dockDestructive)
        case .interrupted: (.stop, .dockWarning)
        case .unknown: (.terminal, .dockSecondaryText)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(spacing: 5) {
                DockIcon(marker.icon, size: 16, color: marker.ink).accessibilityHidden(true)
                marker.ink.opacity(0.35).frame(width: 2)
            }
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        receipt
                        Spacer(minLength: 6)
                        timestamp
                    }
                    receipt
                }
                Text(verbatim: block.command).dockFont(.body, weight: .semibold, design: .monospaced)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                let preview = block.preview
                if !preview.isEmpty {
                    Text(verbatim: expanded ? block.output : preview)
                        .dockFont(.machineMetadata).foregroundStyle(Color.dockSecondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if preview != block.output.trimmingCharacters(in: .newlines) {
                        Button(expanded ? "Collapse" : "Expand output") {
                            withAnimation(DockMotion.animation(reduceMotion: reduceMotion)) { expanded.toggle() }
                        }.buttonStyle(.dockLink)
                    }
                    Spacer(minLength: 0)
                    if let preparePin, TerminalPin.allowed(block.command) {
                        Button("Use for pin") { preparePin(block.command) }.buttonStyle(.dockLink)
                    }
                    DockIconButton(icon: .copy, label: "Copy block", hasBackground: false) { copy(block.copyText) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .dockContextMenu {
            Button("Copy command") { copy(block.command) }
            if !block.output.isEmpty { Button("Copy output") { copy(block.output) } }
            Button("Copy block") { copy(block.copyText) }
            if let preparePin, TerminalPin.allowed(block.command) {
                Button("Use for pin") { preparePin(block.command) }
            }
        }
    }

    private var receipt: some View {
        HStack(spacing: 6) {
            Text(block.outcome.title).foregroundStyle(marker.ink).fontWeight(.medium)
            if block.outcome == .checking {
                Text(block.started, style: .timer).accessibilityLabel("Elapsed time")
            } else {
                Text(block.duration ?? "Duration unavailable")
            }
        }
        .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
        .accessibilityElement(children: .combine)
    }

    private var timestamp: some View {
        Text(block.started.formatted(date: .omitted, time: .standard))
            .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
            .help(block.started.formatted())
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
