import Foundation
import Testing

@testable import Herm

struct UsageDailyRollupTests {
    private func day(_ offset: Int, cost: Double) -> TokenUsageReport.Day {
        .init(
            day: Date(timeIntervalSince1970: Double(offset) * 86_400), inputTokens: 100,
            outputTokens: 20, cacheReadTokens: 0, reasoningTokens: 0,
            estimatedCost: cost, sessions: 1, apiCalls: 1)
    }

    @Test func sortsReplacesDuplicatesAndDoesNotInventMissingDays() {
        let rollup = UsageDailyRollup(daily: [day(5, cost: 9), day(1, cost: 2), day(5, cost: 4)])
        #expect(rollup.points.map(\.cost) == [2, 4])
        #expect(rollup.points.map(\.cumulativeCost) == [2, 6])
        #expect(rollup.total == 6)
        #expect(rollup.average == 3)
        #expect(rollup.peak?.date == day(5, cost: 4).day)
    }

    @Test func emptyAndReportedZeroRemainDifferent() {
        #expect(UsageDailyRollup(daily: []).average == nil)
        #expect(UsageDailyRollup(daily: []).peak == nil)
        let zero = UsageDailyRollup(daily: [day(1, cost: 0)])
        #expect(zero.average == 0)
        #expect(zero.points.count == 1)
    }

    @Test func intervalSelectsOnlyReportedBucketsAndRetainsSeparateTokenKinds() {
        let first = day(1, cost: 0)
        let last = TokenUsageReport.Day(
            day: day(4, cost: 0).day, inputTokens: 40, outputTokens: 10, cacheReadTokens: 8,
            reasoningTokens: 6, estimatedCost: 2.25, sessions: 3, apiCalls: 7)
        let rows = [day(5, cost: 99), day(4, cost: 44), first, last]
        let interval = UsageInterval(rows, selection: first.day...last.day)
        #expect(interval.records == [first, last])
        #expect(interval.cost == 2.25)
        #expect(interval.input == 140 && interval.output == 30)
        #expect(interval.cache == 8 && interval.reasoning == 6)
        #expect(interval.calls == 8 && interval.sessions == 4)
        #expect(UsageInterval(rows, selection: first.day...first.day).records == [first])
        let refreshed = UsageInterval([first], selection: interval.selection)
        #expect(refreshed.selection == nil && refreshed.records == [first])
        #expect(UsageInterval([], selection: interval.selection).records.isEmpty)
    }

    @Test func dragCanRunBackwardsButCannotSelectAnUnreportedEndpoint() {
        let first = day(1, cost: 0)
        let last = day(3, cost: 1)
        let days = [first, last]
        #expect(UsageInterval.range(from: last.day, to: first.day, in: days) == first.day...last.day)
        #expect(UsageInterval.range(from: first.day, to: first.day, in: days) == first.day...first.day)
        #expect(UsageInterval.range(from: first.day, to: day(2, cost: 0).day, in: days) == nil)
    }

    @Test func comparisonFollowsGatewayAndProviderRatherThanRank() {
        let one = QuotaGatewayReading.ID(gateway: "one", provider: "example")
        let two = QuotaGatewayReading.ID(gateway: "two", provider: "example")
        let other = QuotaGatewayReading.ID(gateway: "two", provider: "other")
        let pair = ProviderPair(first: one, second: two)
        #expect(pair.resolved(in: [two, other, one]) == pair)
        #expect(pair.resolved(in: [two, other]) == ProviderPair(first: other, second: two))
        #expect(pair.resolved(in: [one]) == nil)
        #expect(pair.selecting(two, leading: true) == ProviderPair(first: two, second: one))
        #expect(pair.selecting(other, leading: false) == ProviderPair(first: one, second: other))
        #expect(ProviderPair<String>().resolved(in: ["", "named"]) == ProviderPair(first: "", second: "named"))
    }
}
