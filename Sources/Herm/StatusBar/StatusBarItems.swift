import Foundation

/// Every item the status bar can show. Each appears only when its condition is
/// true, and each can be turned off on its own except Needs attention.
enum StatusBarItem: String, CaseIterable, Identifiable {
    case agentActivity, processes, nextSchedule, simulator
    case needsYou, stalled, readyToReview, unpushed, reviewRequested
    case nextMeeting, verification, planProgress, queued, taskSummary, gatewayResources

    case branch, workingTree, behind

    enum Group: String, CaseIterable {
        case liveWork = "Live work"
        case decisions = "Attention and review"
        case sourceControl = "Source control"
        case context = "Context"
    }

    var id: String { rawValue }

    var icon: Ph {
        switch self {
        case .branch: .gitBranch
        case .workingTree: .files
        case .behind: .arrowDown
        case .agentActivity: .pulse
        case .processes: .globe
        case .nextSchedule: .clock
        case .simulator: .deviceMobile
        case .needsYou: .warning
        case .stalled: .hourglass
        case .readyToReview: .checkCircle
        case .unpushed: .arrowUp
        case .reviewRequested: .gitPullRequest
        case .nextMeeting: .calendarBlank
        case .verification: .xCircle
        case .planProgress: .listChecks
        case .queued: .stack
        case .taskSummary: .tray
        case .gatewayResources: .gauge
        }
    }

    var title: String {
        switch self {
        case .branch: "Git branch"
        case .workingTree: "Changed files"
        case .behind: "Behind upstream"
        case .agentActivity: "Running work"
        case .processes: "Local dev server"
        case .nextSchedule: "Next schedule"
        case .simulator: "Simulator"
        case .needsYou: "Needs attention"
        case .stalled: "Agent stalled"
        case .readyToReview: "Ready to review"
        case .unpushed: "Unpushed work"
        case .reviewRequested: "Review requested"
        case .nextMeeting: "Next meeting"
        case .verification: "Verification"
        case .planProgress: "Plan progress"
        case .queued: "Queued prompts"
        case .taskSummary: "Tasks summary"
        case .gatewayResources: "Gateway resources"
        }
    }

    var detail: String {
        switch self {
        case .branch: "Current branch in Source Control"
        case .workingTree: "Changed files and unresolved conflicts"
        case .behind: "Commits behind the last known upstream revision"
        case .agentActivity: "A count of running sessions, routines, and tasks"
        case .processes: "A reachable server started from this workspace’s terminals"
        case .nextSchedule: "The nearest routine in the next 30 minutes"
        case .simulator: "A booted simulator keeps using memory"
        case .needsYou: "Approvals, questions, blocked tasks, and failures"
        case .stalled: "Working with no new output"
        case .readyToReview: "Finished sessions with changes"
        case .unpushed: "Commits that are not on the remote"
        case .reviewRequested: "Pull requests waiting on your review"
        case .nextMeeting: "The nearest event in the next 30 minutes, with Calendar access"
        case .verification: "A failed test run for the current repository state"
        case .planProgress: "Current step in a planned session"
        case .queued: "Prompts waiting for a busy agent"
        case .taskSummary: "Tasks that need you and suggestions from connected sources"
        case .gatewayResources: "CPU, RAM, and storage reported by connected gateways"
        }
    }

    var group: Group {
        switch self {
        case .agentActivity, .processes, .nextSchedule, .simulator: .liveWork
        case .needsYou, .stalled, .readyToReview, .reviewRequested: .decisions
        case .branch, .workingTree, .behind, .unpushed, .verification: .sourceControl
        case .nextMeeting, .planProgress, .queued, .taskSummary, .gatewayResources: .context
        }
    }

    /// The attention queue always appears when it has work.
    var isLocked: Bool { self == .needsYou }

    var isOnByDefault: Bool {
        isLocked || self == .nextSchedule || self == .nextMeeting || self == .taskSummary || self == .gatewayResources
    }

    /// Where the item's data comes from, so the gateway decides whether it can show.
    var resource: BackendReach.Resource {
        switch self {
        case .branch, .workingTree, .behind, .unpushed, .verification: .repositoryFiles
        case .processes: .localPreviews
        case .reviewRequested: .pullRequests
        case .nextMeeting: .macCalendar
        case .simulator: .simulator
        default: .hermes
        }
    }
}
