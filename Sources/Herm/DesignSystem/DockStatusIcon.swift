import SwiftUI

/// Shared status marks for compact lists. Running keeps Herm's existing loading animation.
enum DockStatusIconState: String, CaseIterable, Sendable {
    case pending, running, complete, failed, blocked, review, scheduled, unknown
    case open, draft, merged, closed

    static func githubEvent(_ event: String) -> Self? {
        switch event {
        case "closed": .closed
        case "reopened": .open
        case "merged": .merged
        case "ready_for_review", "review_requested": .review
        case "convert_to_draft": .draft
        default: nil
        }
    }

    var icon: Ph {
        switch self {
        case .pending: .circleDashed
        case .running: .circleNotch
        case .complete: .checkCircle
        case .failed, .closed: .xCircle
        case .blocked: .warningCircle
        case .review: .eye
        case .scheduled: .clock
        case .unknown: .question
        case .open: .gitPullRequest
        case .draft: .pencilSimple
        case .merged: .gitMerge
        }
    }

    var color: Color {
        switch self {
        case .pending, .scheduled: DockStatusTone.queued.color
        case .running: DockStatusTone.working.color
        case .complete, .open: .dockSuccess
        case .failed, .closed: .dockDestructive
        case .blocked: .dockWarning
        case .review: DockStatusTone.review.color
        case .merged: .dockMerged
        case .unknown: .dockMetadataText
        case .draft: .dockSecondaryText
        }
    }
}

struct DockStatusIcon: View {
    let state: DockStatusIconState
    var size: CGFloat = 14
    var animates = true

    var body: some View {
        Group {
            if state == .running {
                DockLoadingIndicator(size: size, color: state.color, paused: !animates)
            } else {
                DockIcon(state.icon, size: size, color: state.color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(state.rawValue.capitalized)
    }
}
