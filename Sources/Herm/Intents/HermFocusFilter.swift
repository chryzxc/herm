import AppIntents
import Foundation

enum HermFocusNotifications: String, AppEnum {
    case all, approvalsAndFailures, none

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Notifications")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .all: "All", .approvalsAndFailures: "Approvals and failures only", .none: "None",
    ]
}

struct HermFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Filter Herm"
    static let description = IntentDescription("Choose which Herm notifications to receive during this Focus.")

    @Parameter(title: "Notifications", default: .all)
    var notifications: HermFocusNotifications

    @Parameter(title: "Routine notifications", default: true)
    var includesRoutines: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Herm notifications")
    }

    var appContext: FocusFilterAppContext {
        FocusFilterAppContext(
            notificationFilterPredicate: ControlTowerNotificationPolicy.focusPredicate(
                notifications, includesRoutines: includesRoutines))
    }

    func perform() async throws -> some IntentResult { .result() }
}
