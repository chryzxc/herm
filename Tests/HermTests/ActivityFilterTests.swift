import Foundation
import Testing

@testable import Herm

struct ActivityFilterTests {
    @Test func recordFiltersComposeAndResetWithoutChangingTotals() {
        var range = WorkRange()
        range.pullRequests = [.init(repo: "sample", number: 42, title: "Review", url: nil, mergedAt: .now)]
        range.commits = [.init(repo: "sample", hash: "abcd", subject: "Change", date: .now)]
        range.hasUsage = true
        var filter = WorkRecordFilter(query: " SAMPLE ")
        #expect(filter.records(in: range, jobNames: [:]).pullRequests.count == 1)
        filter.toggle(.commits)
        let result = filter.records(in: range, jobNames: [:])
        #expect(result.commits == range.commits)
        #expect(result.pullRequests.isEmpty)
        filter.query = "#42"
        #expect(filter.records(in: range, jobNames: [:]).isEmpty)
        filter.toggle(.commits)
        #expect(filter.records(in: range, jobNames: [:]).pullRequests == range.pullRequests)
        filter.query = "AbC"
        #expect(filter.records(in: range, jobNames: [:]).commits.count == 1)
        filter.query = ""
        #expect(filter.records(in: range, jobNames: [:]) == range)
    }

    @Test func failedRunSelectionUsesIndividualOutcomesBeforeGrouping() {
        var range = WorkRange()
        range.runs = ["success", "timeout"].map {
            CronRunSummary(id: $0, status: $0, jobID: "job", source: nil, claimedAt: nil, error: nil)
        }
        let filter = WorkRecordFilter(kind: .failures, query: "cleanup")
        #expect(filter.records(in: range, jobNames: ["job": "Daily cleanup"]).runs.map(\.id) == ["timeout"])
        #expect(filter.records(in: range, jobNames: [:]).isEmpty)
        #expect(WorkRecordFilter.Kind.runs.count(in: range) == 2)
    }

    @Test func rankingFollowsSelectedMetricAndMatchesProviders() {
        let models: [TokenUsageReport.Model] = [
            .init(
                model: "Beta", inputTokens: 40, outputTokens: 1, estimatedCost: 0, sessions: 1, apiCalls: 9,
                tasks: [], providers: ["Example"]),
            .init(
                model: "Alpha", inputTokens: 2, outputTokens: 1, estimatedCost: 0.2, sessions: 1, apiCalls: 2, tasks: []
            ),
        ]
        #expect(UsageModelRanking.cost.rows(models, query: "").first?.model == "Alpha")
        #expect(UsageModelRanking.tokens.rows(models, query: "").first?.model == "Beta")
        #expect(UsageModelRanking.calls.rows(models, query: "").first?.model == "Beta")
        #expect(UsageModelRanking.sessions.rows(models, query: "").first?.model == "Alpha")
        #expect(UsageModelRanking.cost.rows(models, query: " example ") == [models[0]])
        #expect(UsageModelRanking.tokens.rows(models, query: "ALP") == [models[1]])
        #expect(UsageModelRanking.tokens.rows(models, query: "missing").isEmpty)
    }
}
