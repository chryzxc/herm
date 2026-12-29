import SwiftUI

/// A bounded, content-free projection. Never take a bitmap of a web view, shell or transcript.
enum InspectorMiniature: Equatable {
    case timeline([Bool])
    case changes(staged: Int, total: Int)
    case reference(String)
    case concealed

    var description: String {
        switch self {
        case .timeline(let turns):
            let recent = turns.suffix(8)
            guard !recent.isEmpty else { return "No messages loaded" }
            let noun = recent.count == 1 ? "message" : "messages"
            return "\(recent.count) recent \(noun), \(recent.filter { $0 }.count) from you"
        case .changes(let staged, let total): return "\(staged) staged · \(total) changed"
        case .reference(let title): return title
        case .concealed: return "Preview hidden"
        }
    }
}

struct InspectorMiniatureView: View {
    let value: InspectorMiniature

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch value {
            case .timeline(let turns):
                if turns.isEmpty { DockIcon(.chatCircle) } else { NavigatorTurns(turns: turns) }
            case .changes(let staged, let total):
                HStack(spacing: 8) {
                    DockIcon(.gitBranch)
                    if total > 0 { DockProgressBar(fraction: Double(staged) / Double(total), height: 6) }
                }
            case .reference: DockIcon(.gitBranch, color: .dockAccent)
            case .concealed: DockIcon(.eyeSlash, color: .dockSecondaryText)
            }
            Text(value.description).font(.system(size: 11)).lineLimit(2)
        }
        .foregroundStyle(Color.dockPrimaryText)
        .frame(width: 180, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.description)
    }
}

/// One mark per message, aligned by speaker. Length never depends on private text.
struct NavigatorTurns: View {
    let turns: [Bool]

    var body: some View {
        let recent = Array(turns.suffix(8))
        VStack(spacing: 3) {
            if recent.isEmpty { DockIconLabel("No messages loaded", icon: .chatCircle).font(.caption) }
            ForEach(recent.indices, id: \.self) { index in
                let mine = recent[index]
                HStack(spacing: 4) {
                    if !mine { Circle().frame(width: 6, height: 6) }
                    Capsule().frame(maxWidth: mine ? 64 : 108).frame(height: 6)
                }
                .foregroundStyle(mine ? Color.dockAccent : Color.dockSecondaryText.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(InspectorMiniature.timeline(recent).description)
    }
}
