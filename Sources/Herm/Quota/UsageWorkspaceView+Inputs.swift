import Foundation

extension UsageWorkspaceView {
    struct Inputs: Equatable {
        let report: TokenUsageReport?
        let year: [TokenUsageReport.Day]?
        let session: SessionUsageSummary?
        let usageRefresh: ProjectionRefreshState?
        let yearRefresh: ProjectionRefreshState?
        let providersRefresh: ProjectionRefreshState?

        @MainActor init(control: ControlCenterModel) {
            report = control.tokenUsage
            year = control.yearActivity
            session = control.sessionUsage
            usageRefresh = control.refreshState(for: "token.usage")
            yearRefresh = control.refreshState(for: "usage.year")
            providersRefresh = control.refreshState(for: "usage.providers")
        }
    }
}
