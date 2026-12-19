import Foundation
import Testing

@testable import Herm

@MainActor
struct AutomationInventoryTests {
    @Test func duplicateJobIDsStaySeparate() {
        let main = ScheduleKey(profile: "default", job: "shared")
        let other = ScheduleKey(profile: "example-a", job: "shared")
        let keys = Set([main, other])
        #expect(keys.count == 2)
        #expect(keys.allSatisfy { ScheduleScope.everyone.includes($0.profile) })
        #expect(!ScheduleScope.bots.includes(main.profile))
        #expect(ScheduleScope.bots.includes(other.profile))
        #expect(!ScheduleScope.profile(main.profile).includes(other.profile))
        #expect(ScheduleScope.profile(other.profile).includes(other.profile))
    }

    @Test func failedRunDoesNotChangeScheduleState() {
        let job = CronSummary(
            id: "report", name: "Report", schedule: "0 8 * * *", enabled: true, nextRun: nil,
            lastRunAt: "2026-12-19T08:00:00Z", lastStatus: "failed", lastError: "Timed out")
        let item = ScheduleItem(
            id: ScheduleKey(profile: "default", job: job.id), owner: "Reports", job: job,
            state: .active, runs: [], next: nil)
        #expect(ScheduleState.failed.includes(item))
        #expect(ScheduleState.active.includes(item))
        #expect(!ScheduleState.paused.includes(item))
    }

    @Test func stateAndSearchAreIndependent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let past = ISO8601DateFormatter().string(from: now.addingTimeInterval(-90))
        func make(_ enabled: Bool, next: String?) -> CronSummary {
            CronSummary(id: "fixture-42", name: "Daily summary", schedule: "0 8 * * *", enabled: enabled, nextRun: next)
        }
        let late = make(true, next: past)
        #expect(ScheduleState.classify(late, now: now) == .overdue)
        #expect(ScheduleState.classify(make(false, next: past), now: now) == .paused)
        #expect(ScheduleState.classify(make(true, next: nil), now: now) == .active)
        let item = ScheduleItem(
            id: ScheduleKey(profile: "example-a", job: late.id), owner: "Reports", job: late,
            state: .overdue, runs: [], next: nil)
        #expect(item.matches("REPORTS"))
        #expect(item.matches("sum"))
        #expect(item.matches("42"))
        #expect(!item.matches("unrelated"))
    }
}
