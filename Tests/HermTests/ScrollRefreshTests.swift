import AppKit
import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
private final class ScrollRefreshClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var title = "Existing conversation"

    private var row: [String: Any] {
        ["id": "scroll-refresh", "title": title, "source": "cli", "model": "fixture"]
    }

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == HermesFeatureIDs.ID.sessionList.rawValue { return ["sessions": [row]] }
        return ["sessions": []]
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/profiles/sessions/sidebar") { return ["recents": ["sessions": []]] }
        return ["sessions": [row]]
    }
}

@MainActor
struct ScrollRefreshTests {
    @Test func unchangedQuietRefreshDoesNotPublishWorkspaceChanges() async throws {
        let client = ScrollRefreshClient()
        let model = DockModel(initialSessionID: "scroll-refresh", rpcClient: client)
        defer { model.shutdown() }
        await model.loadSessions(quiet: true)?.value
        try await Task.sleep(for: .milliseconds(30))

        var updates = 0
        let subscription = model.workspacePresentationChanges.sink { updates += 1 }
        for _ in 0..<3 { await model.loadSessions(quiet: true)?.value }
        try await Task.sleep(for: .milliseconds(30))
        #expect(updates == 0)

        client.title = "Renamed conversation"
        await model.loadSessions(quiet: true)?.value
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.currentSessionTitle == "Renamed conversation")
        #expect(updates > 0)
        withExtendedLifetime(subscription) {}
    }
}

@MainActor
struct ActivityRefreshPublicationTests {
    @Test func unchangedActivityRefreshDoesNotInvalidateWorkspace() async throws {
        let client = ScrollRefreshClient()
        let model = DockModel(initialSessionID: "scroll-refresh", rpcClient: client)
        defer { model.shutdown() }
        await model.loadSessions(quiet: true)?.value
        try await Task.sleep(for: .milliseconds(30))
        var updates = 0
        let subscription = model.workspacePresentationChanges.sink { updates += 1 }
        model.refreshSessionIndexAfterActivity()
        await model.sessionLoadTask?.value
        try await Task.sleep(for: .milliseconds(30))
        #expect(updates == 0)
        #expect(!model.isLoadingSessions)
        withExtendedLifetime(subscription) {}
    }
}

struct CallbackGapSummaryTests {
    @Test func summarizesObservedGapsWithoutAssumingRefreshRate() {
        #expect(HermPerformanceRecorder.gapSummary([]) == "unavailable")
        let summary = HermPerformanceRecorder.gapSummary([1.0 / 60, 0.06, 0.2])
        #expect(summary.contains("p50=60.0ms"))
        #expect(summary.contains(">50ms=2 >100ms=1"))
    }
}

@MainActor
@Suite(.serialized)
struct ScrollRedrawHoldTests {
    @Test func otherWindowsNeitherDelayNorReleaseAScrollingWindow() {
        let first = NSWindow()
        let second = NSWindow()
        defer { reset() }
        DockScrollActivity.recordScroll(in: first, at: 10)
        #expect(DockScrollActivity.remainingRedrawHold(in: second, at: 10) == 0)
        DockScrollActivity.recordPress(in: second, at: 10)
        #expect(DockScrollActivity.remainingRedrawHold(in: first, at: 10) > 0)
        DockScrollActivity.recordPress(in: first, at: 10)
        #expect(DockScrollActivity.remainingRedrawHold(in: first, at: 10) == 0)
    }

    private func scroll() {
        DockScrollActivity.recordPress(at: -.infinity)
        DockScrollActivity.recordScroll(at: ProcessInfo.processInfo.systemUptime)
    }

    private func reset() {
        DockScrollActivity.recordPress(at: -.infinity)
        DockScrollActivity.recordScroll(at: -.infinity)
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func redrawsRunImmediatelyWithoutAScroll() {
        reset()
        var redraws = 0
        DockScrollRedrawHold().run { redraws += 1 }
        #expect(redraws == 1)
    }

    @Test func redrawsDuringAScrollBecomeOneAfterItSettles() async throws {
        defer { reset() }
        var redraws = 0
        let hold = DockScrollRedrawHold()
        scroll()
        for _ in 0..<3 { hold.run { redraws += 1 } }
        #expect(redraws == 0)
        try await wait { redraws > 0 }
        #expect(redraws == 1)
        hold.run { redraws += 1 }
        #expect(redraws == 2)
    }

    @Test func aClickDuringMomentumRedrawsAtOnceAndReplacesThePendingRedraw() async throws {
        defer { reset() }
        var redraws = 0
        let hold = DockScrollRedrawHold()
        scroll()
        hold.run { redraws += 1 }
        DockScrollActivity.recordPress(at: ProcessInfo.processInfo.systemUptime)
        hold.run { redraws += 1 }
        #expect(redraws == 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(redraws == 1)
    }

    @Test func aLongScrollCannotHoldARedrawPastItsLimit() async throws {
        defer { reset() }
        var redraws = 0
        let hold = DockScrollRedrawHold(limit: 0.1)
        scroll()
        hold.run { redraws += 1 }
        try await wait {
            scroll()
            return redraws > 0
        }
        #expect(redraws == 1)
    }
}
