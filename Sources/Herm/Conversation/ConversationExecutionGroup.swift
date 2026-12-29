import SwiftUI

/// Dispatches are displayed separately, but still break a run in the original trace.
struct ConversationExecutionGroup: Identifiable {
    var steps: [TurnActivitySegment]
    var id: String { steps[0].id }

    static func make(_ segments: [TurnActivitySegment], workerIDs: Set<String>) -> [Self] {
        var result: [Self] = []
        var previous: ActiveToolCall?
        for segment in segments {
            guard segment.records.isEmpty, let call = segment.calls.first else {
                previous = nil
                continue
            }
            let eligible =
                call.isComplete && !call.didFail && call.outputRisk == nil && call.diffPreview == nil
                && !workerIDs.contains(call.id) && call.name != ActiveToolCall.thinkingName
                && call.name != ActiveToolCall.compactionName && call.app == nil
                && (call.evidence?.failureTail.isEmpty ?? true)
            if eligible, let last = previous, last.name == call.name, last.agentID == call.agentID,
                last.childSessionID == call.childSessionID
            {
                result[result.count - 1].steps.append(segment)
            } else {
                result.append(Self(steps: [segment]))
            }
            previous = eligible ? call : nil
        }
        return result
    }
}

struct ExecutionDisclosure<Content: View>: View {
    let title: String
    let detail: String
    let icon: Ph
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion || !DockThemeStyle.current.animates)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    DockIcon(icon, size: 13, color: .dockSecondaryText).frame(width: 16)
                    Text(title).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1).layoutPriority(1)
                    Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    DockIcon(.caretRight, size: 10, color: .dockSecondaryText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityLabel(title + ". " + detail)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                VStack(alignment: .leading, spacing: 6, content: content)
                    .padding(.leading, 16)
                    .overlay(alignment: .leading) { Color.dockBorder.frame(width: 1).padding(.leading, 7) }
                    .transition(.opacity)
            }
        }
    }
}
