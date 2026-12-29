import Foundation
import SwiftUI
import Testing

@testable import Herm

struct PullRequestPresentationTests {
    @Test func sharedStatusIconsFollowProviderStates() {
        func check(_ status: String, _ conclusion: String?) -> DockStatusIconState {
            GitHubCheckSummary(id: "1", name: "CI", status: status, conclusion: conclusion, detailsURL: nil)
                .statusIconState
        }
        #expect(check("queued", nil) == .pending)
        #expect(check("in_progress", nil) == .running)
        #expect(check("completed", "success") == .complete)
        #expect(check("completed", "failure") == .failed)
        #expect(check("completed", "skipped") == .unknown)
        #expect(DockStatusIconState.githubEvent("merged") == .merged)
        #expect(DockStatusIconState.githubEvent("labeled") == nil)
        #expect(KanbanLane.blocked.statusIconState == .blocked)
        #expect(KanbanLane.review.statusIconState == .review)
    }
    @Test func summaryIncludesSubmittedBotReviewsAndDeduplicatesRequests() {
        var pr = record()
        pr.author = "author"
        pr.requestedReviewers = ["Alice"]
        pr.reviews = [
            .init(id: "1", author: "alice", state: "APPROVED", submittedAt: .now, webURL: nil),
            .init(id: "2", author: "chatgpt-codex-connector[bot]", state: "COMMENTED", submittedAt: .now, webURL: nil),
            .init(id: "3", author: "author", state: "COMMENTED", submittedAt: .now, webURL: nil),
            .init(id: "4", author: "pending", state: "PENDING", submittedAt: nil, webURL: nil),
        ]
        #expect(pr.summaryReviewers == ["Alice", "chatgpt-codex-connector[bot]"])
    }

    private func record() -> PullRequestRecord {
        PullRequestCenterAPI().parse(
            [
                "number": 1, "title": "Fixture", "head": ["ref": "feature", "sha": String(repeating: "a", count: 40)],
                "base": ["ref": "main", "sha": String(repeating: "b", count: 40)],
            ], repository: GitHubReferenceParser.repository("owner/repo")!, localPath: "")!
    }

    @Test(arguments: ["clean", "draft", "failing", "unknown", "conflicted", "closed", "merged"])
    func conflictActionsRequireAnOpenConflictedSnapshot(state: String) {
        var pr = record()
        pr.mergeability = .mergeable
        switch state {
        case "draft": pr.isDraft = true
        case "failing":
            pr.mergeState = "UNSTABLE"
            pr.checks = [.init(id: "1", name: "Tests", status: "completed", conclusion: "failure", detailsURL: nil)]
        case "unknown": pr.mergeability = .unknown
        case "conflicted": pr.mergeability = .conflicting
        case "closed":
            pr.state = "closed"
            pr.mergeability = .conflicting
        case "merged":
            pr.state = "closed"
            pr.mergedAt = .now
            pr.mergeability = .conflicting
        default: break
        }
        #expect(pr.canAnalyzeConflicts == (state == "conflicted"))
        if state == "conflicted" {
            pr.baseRevision = nil
            #expect(!pr.canAnalyzeConflicts)
        }
    }

    @Test func lifecycleIconsStayIndependentOfReadiness() {
        var pr = record()
        #expect(pr.presentationIcon == .gitPullRequest)
        pr.checks = [.init(id: "1", name: "Build", status: "completed", conclusion: "failure", detailsURL: nil)]
        #expect(pr.presentationIcon == .gitPullRequest)
        pr.isDraft = true
        #expect(pr.presentationIcon == .pencilSimple)
        pr.state = "closed"
        #expect(pr.presentationIcon == .xCircle)
        pr.mergedAt = .now
        #expect(pr.presentationIcon == .gitMerge)
    }

    @Test func lifecycleAndReadinessHaveSeparateColors() {
        var pr = record()
        #expect(pr.presentationColor == Color.dockSuccess)
        #expect(pr.readinessColor == Color.dockSecondaryText)
        pr.isDraft = true
        #expect(pr.presentationColor == Color.dockSecondaryText)
        #expect(pr.readinessColor == Color.dockSecondaryText)
        pr.mergeability = .conflicting
        #expect(pr.readinessLabel == "Conflicts")
        #expect(pr.presentationColor == Color.dockSecondaryText)
        #expect(pr.readinessColor == Color.dockWarning)
        pr.isDraft = false
        pr.mergeability = .mergeable
        pr.checks = [.init(id: "1", name: "Tests", status: "completed", conclusion: "failure", detailsURL: nil)]
        #expect(pr.presentationColor == Color.dockSuccess)
        #expect(pr.readinessColor == Color.dockDestructive)
        pr.state = "closed"
        #expect(pr.presentationColor == Color.dockDestructive)
        #expect(pr.readinessColor == Color.dockDestructive)
        pr.mergedAt = .now
        #expect(pr.presentationColor == Color.dockMerged)
        #expect(pr.readinessColor == Color.dockMerged)
    }

    @Test func readinessDistinguishesReviewWorkFromWarningsAndUnknowns() {
        var pr = record()
        pr.checksAvailable = true
        pr.reviewDecision = "CHANGES_REQUESTED"
        #expect(pr.readinessColor == DockAccentColor.pink.color)
        #expect(pr.reviewColor == DockAccentColor.pink.color)
        pr.reviewDecision = "REVIEW_REQUIRED"
        #expect(pr.readinessColor == DockCategoryTone.review.color)
        #expect(pr.reviewColor == DockCategoryTone.review.color)
        pr.reviewDecision = nil
        #expect(pr.readinessLabel == "No checks")
        #expect(pr.readinessColor == Color.dockSecondaryText)
        pr.checks = [.init(id: "1", name: "Tests", status: "completed", conclusion: "success", detailsURL: nil)]
        #expect(pr.readinessColor == Color.dockSuccess)
    }

    @Test func changeCategoriesDoNotUseWarningOrInteractionColors() {
        #expect(PullRequestChangeCategory.docs.color == DockAccentColor.amber.color)
        #expect(PullRequestChangeCategory.config.color == DockAccentColor.cyan.color)
    }

    @Test func lifecycleMenusOfferOnlyApplicableTransitions() {
        var pr = record()
        #expect(pr.availableStatusActions == [.draft, .closed])
        pr.isDraft = true
        #expect(pr.availableStatusActions == [.readyForReview, .closed])
        pr.state = "closed"
        #expect(pr.availableStatusActions == [.reopened])
        pr.mergedAt = .now
        #expect(pr.availableStatusActions.isEmpty)
    }

    @Test func checksSummarySeparatesMissingCoverageFromNoChecksAndOmitsZeroCounts() {
        var pr = record()
        #expect(pr.checksSummary == "Check status incomplete")
        pr.checksAvailable = true
        #expect(pr.checksSummary == "No checks reported")
        pr.checks = [.init(id: "1", name: "Tests", status: "completed", conclusion: "failure", detailsURL: nil)]
        #expect(pr.checksSummary == "1 failed")
        pr.checksAvailable = false
        #expect(pr.checksSummary == "1 failed · Check status incomplete")
    }

    @Test func checkProgressDoesNotClaimUnavailableResults() {
        var pr = record()
        #expect(pr.checkProgress == nil)
        pr.headRevision = "head"
        pr.checksAvailable = true
        pr.checks = [
            .init(id: "1", name: "Tests", status: "completed", conclusion: "success", detailsURL: nil),
            .init(id: "2", name: "Build", status: "in_progress", conclusion: nil, detailsURL: nil),
        ]
        #expect(pr.checkProgress == "1/2")
        pr.checks.append(.init(id: "3", name: "Optional", status: "completed", conclusion: "skipped", detailsURL: nil))
        pr.checks.append(.init(id: "4", name: "Neutral", status: "completed", conclusion: "neutral", detailsURL: nil))
        #expect(pr.checkProgress == "1/4")
        #expect(pr.checkStatus == .pending)
        pr.mergedAt = .now
        #expect(pr.checkStatus == .pending)
        pr.checks = [.init(id: "5", name: "Tests", status: "completed", conclusion: "failure", detailsURL: nil)]
        #expect(pr.checkStatus == .failure)
        pr.checks = [.init(id: "6", name: "Tests", status: "completed", conclusion: "skipped", detailsURL: nil)]
        #expect(pr.checkStatus == .neutral)
        pr.checks = []
        #expect(pr.checkStatus == .empty)
        pr.checksAvailable = false
        #expect(pr.checkProgress == nil)
        #expect(pr.checkStatus == .unknown)
    }

    @Test func onlyPassedChecksUseTheCheckmarkInTheProgressPill() {
        #expect(PullRequestRecord.CheckStatus.pending.progressIcon == .circleNotch)
        #expect(PullRequestRecord.CheckStatus.success.progressIcon == .checkCircle)
        #expect(PullRequestRecord.CheckStatus.failure.progressIcon == .xCircle)
        #expect(PullRequestRecord.CheckStatus.neutral.progressIcon == .minusCircle)
        #expect(PullRequestRecord.CheckStatus.empty.progressIcon == nil)
        #expect(PullRequestRecord.CheckStatus.unknown.progressIcon == nil)
    }

    @Test func activityTracksUseProviderKindsAndPreserveSelectionAcrossRefresh() {
        var pr = record()
        pr.createdAt = Date(timeIntervalSince1970: 1)
        pr.reviews = [
            .init(
                id: "1", author: "ada", state: "CHANGES_REQUESTED", submittedAt: .init(timeIntervalSince1970: 3),
                webURL: nil)
        ]
        let request = PullRequestEvent(
            id: "1", kind: "review_requested", actor: "lee", detail: "ada", createdAt: .init(timeIntervalSince1970: 2))
        let commit = PullRequestCommit(
            id: "1", message: "Approved", author: "lee", authorAvatarURL: nil, committedAt: nil, webURL: nil)
        let items = PullRequestActivityInput(record: pr, comments: [], commits: [commit], events: [request]).items()
        #expect(items.map(\.activity) == [.commit, .lifecycle, .reviewRequest, .review("CHANGES_REQUESTED")])
        #expect(items.first?.date == nil)
        #expect(items.last?.summary == "Changes Requested")
        #expect(PullRequestActivityTimeline.position(in: items, selection: "review:1") == 3)
        #expect(PullRequestActivityTimeline.position(in: Array(items.dropFirst()), selection: "review:1") == 2)
        #expect(PullRequestActivityTimeline.position(in: items, selection: "review:missing") == nil)
        #expect(PullRequestActivityTimeline.position(in: [], selection: nil) == nil)
        #expect(PullRequestActivityTimeline.position(in: Array(items.suffix(1)), selection: "review:1") == nil)
        #expect(PullRequestActivityTimeline.destination(from: nil, delta: 1, count: 4) == 0)
        #expect(PullRequestActivityTimeline.destination(from: nil, delta: -1, count: 4) == 3)
        #expect(PullRequestActivityTimeline.destination(from: 2, delta: 1, count: 4) == 3)
        #expect(PullRequestActivityTimeline.destination(from: 3, delta: 1, count: 4) == nil)
        #expect(PullRequestActivityTimeline.destination(from: 0, delta: -1, count: 4) == nil)
    }

    @Test func activityCountIncludesReviewsWithoutPhantomItemsOrRepeatedActor() {
        var pr = record()
        #expect(PullRequestActivityInput(record: pr, comments: [], commits: [], events: []).items().isEmpty)
        pr.reviews = [
            .init(
                id: "review", author: "ada", state: "APPROVED", submittedAt: Date(timeIntervalSince1970: 2), webURL: nil
            )
        ]
        let event = PullRequestEvent(
            id: "event", kind: "labeled", actor: "ada", detail: "bug", createdAt: Date(timeIntervalSince1970: 1))
        let activity = PullRequestActivityInput(record: pr, comments: [], commits: [], events: [event])
        let items = activity.items()
        #expect(items.count == 2)
        #expect(items[0].summary == "added the bug label")
        #expect(items[0].author == "ada")
        #expect(items[1].id == "review:review")
        pr.title = "Renamed summary"
        pr.body = "Edited summary"
        #expect(PullRequestActivityInput(record: pr, comments: [], commits: [], events: [event]) == activity)
        #expect(PullRequestActivityInput(record: pr, comments: [], commits: [], events: []) != activity)
    }
}
