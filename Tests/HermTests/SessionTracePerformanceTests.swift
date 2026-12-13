import AppKit
import Combine
import SwiftUI
import Testing

@testable import Herm

@MainActor
@Test func timelineDisclosedRowsReuseTheProjectionAndSearchFindsAncestors() {
    let rows = [
        SessionTraceRow(id: "parent", kind: .agent, title: "Parent", timing: .unavailable),
        SessionTraceRow(id: "child", parentID: "parent", kind: .tool, title: "Read fixture", timing: .unavailable),
    ]
    let cache = SessionTracePreparationCache()
    #expect(cache.visible(rows, collapsed: ["parent"]).map(\.row.id) == ["parent"])
    #expect(cache.visible(rows, collapsed: ["parent"]).map(\.row.id) == ["parent"])
    #expect(cache.disclosureBuildCount == 1)
    #expect(cache.visible(rows, collapsed: []).map(\.row.id) == ["parent", "child"])
    #expect(cache.disclosureBuildCount == 2)
    let search = SessionTracePreparationCache.Search(turnID: "turn", laneID: nil, rows: rows, query: "fixture")
    #expect(search.matches().map(\.row.id) == ["parent", "child"])
}

@MainActor
struct SessionTracePerformanceTests {
    @Test func liveToolChangesReuseTheSelectedSessionsBotHistory() {
        let model = DockModel(initialSessionID: "trace", loadArchives: false)
        model.messages = [ChatMessage(role: .user, text: "Start")]
        let records = (0..<1_200).map { index in
            BotActivityRecord(
                id: "dispatch-\(index)", originSessionID: "trace", botID: "fixture-bot", botName: "Fixture Bot",
                summary: "Work", state: .completed)
        }
        model.restoreBotActivityArchive(["trace": records])
        let trace = SessionTraceModel()
        trace.update(model)
        let initial = trace.botHistoryBuildCount
        #expect(trace.turns.count == records.count + 1)
        model.activeToolCalls = [
            ActiveToolCall(
                id: "live-tool", name: "terminal", input: "", context: "", startedAt: .now,
                isComplete: false)
        ]
        model.appendBotActivityRecord(
            BotActivityRecord(
                id: "unrelated", originSessionID: "other", botID: "fixture-bot", botName: "Fixture Bot",
                summary: "Elsewhere"))
        trace.update(model)
        #expect(trace.botHistoryBuildCount == initial)
        model.appendBotActivityRecord(
            BotActivityRecord(
                id: "current", originSessionID: "trace", botID: "fixture-bot", botName: "Fixture Bot", summary: "Here"))
        trace.update(model)
        #expect(trace.botHistoryBuildCount == initial + 1)
        #expect(trace.turns.count == records.count + 2)
    }

    @Test func pixelMovementPublishesOnlyWhenBufferedRowsChange() {
        let viewport = SessionTraceRowViewport()
        let host = NSView()
        var updates = 0
        let subscription = viewport.rowWindow.$range.dropFirst().sink { _ in updates += 1 }
        for offset in 1...5 {
            viewport.update(host: host, rect: CGRect(x: 0, y: CGFloat(offset), width: 1, height: 360))
        }
        #expect(viewport.visibleRect.minY == 5)
        #expect(updates == 0)
        viewport.update(host: host, rect: CGRect(x: 0, y: 35, width: 1, height: 360))
        #expect(updates == 1)
        withExtendedLifetime(subscription) {}
    }

    @Test func traceVisibilityStaysActiveWhileAnExpandedWindowIsVisible() {
        let visibility = SessionTraceWindowVisibility()
        let inspector = UUID()
        let expanded = UUID()
        visibility.update(inspector, visible: false)
        #expect(!visibility.isVisible)
        visibility.update(expanded, visible: true)
        #expect(visibility.isVisible)
        visibility.update(expanded, visible: nil)
        #expect(!visibility.isVisible)
        visibility.update(inspector, visible: nil)
        #expect(visibility.isVisible)
    }

    @Test func preparationReusesUnchangedHistoryAndRebuildsForChanges() {
        let start = Date(timeIntervalSince1970: 1_000)
        var turn = SessionTraceTurn(
            id: "one", title: "Request", start: start,
            rows: [.init(id: "root", kind: .turn, title: "Request", start: start, timing: .runtime)])
        let cache = SessionTracePreparationCache()
        #expect(cache.prepare(turn).lanes.lanes.count == 1)
        for _ in 0..<20 { _ = cache.prepare(turn) }
        #expect(cache.buildCount == 1)
        turn.rows.append(.init(id: "tool", parentID: "root", kind: .tool, title: "Tool", timing: .unavailable))
        #expect(cache.prepare(turn).crew.ownerByRow["tool"] == "root")
        #expect(cache.buildCount == 2)
    }

    final class Evaluations {
        var labels = 0
        var bars = 0
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1"))
    func profileTimelineScrolling() async throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let rows = (0..<1_000).map { index in
            SessionTraceRow(
                id: "row-\(index)", kind: .tool, title: "Tool \(index)",
                start: start.addingTimeInterval(Double(index)), duration: 1, timing: .runtime)
        }
        let host = NSHostingView(
            rootView: SessionTraceCanvas(
                turns: [.init(id: "profile", title: "Profile", start: start, rows: rows)], connected: false))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        func observer(_ view: NSView) -> SessionTraceViewportObserver.Observer? {
            (view as? SessionTraceViewportObserver.Observer) ?? view.subviews.lazy.compactMap(observer).first
        }
        let viewport = try #require(observer(host)).viewport
        let cpuStart = mainThreadCPUMilliseconds()
        var timings: [Double] = []
        for step in 0..<120 {
            let started = DispatchTime.now().uptimeNanoseconds
            viewport.scroll(to: step < 60 ? step * 4 : (120 - step) * 4, centered: true)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            try await Task.sleep(for: .milliseconds(8))
        }
        let cpu = mainThreadCPUMilliseconds() - cpuStart
        let sorted = timings.sorted()
        print(
            "timeline_scroll p50_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) max_ms=\(sorted.last ?? 0) main_cpu_ms=\(cpu)"
        )
    }

    @Test func longTimelinePreparesOnlyNearbyRows() async throws {
        #if DEBUG
            let start = Date(timeIntervalSince1970: 1_000)
            let rows = (0..<1_000).map { index in
                SessionTraceRow(
                    id: "row-\(index)", kind: .tool, title: "Tool \(index)",
                    start: start.addingTimeInterval(Double(index)), duration: 1, timing: .runtime)
            }
            let evaluations = Evaluations()
            let root = SessionTraceCanvas(
                turns: [.init(id: "long", title: "Long request", start: start, rows: rows)],
                connected: true
            )
            .environment(\.conversationRowEvaluation) { name, _ in
                if name == "timeline-label" { evaluations.labels += 1 }
                if name == "timeline-bar" { evaluations.bars += 1 }
            }
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.orderOut(nil) }
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            print("timeline_rows labels=\(evaluations.labels) bars=\(evaluations.bars)")
            #expect(evaluations.labels > 0 && evaluations.labels < 200)
            #expect(evaluations.bars > 0 && evaluations.bars < 200)
            func observer(_ view: NSView) -> SessionTraceViewportObserver.Observer? {
                (view as? SessionTraceViewportObserver.Observer) ?? view.subviews.lazy.compactMap(observer).first
            }
            let viewport = try #require(observer(host)).viewport
            // Finished runs open at their beginning. Live runs still follow the tail.
            #expect(SessionTraceRowViewport.range(count: rows.count, rect: viewport.visibleRect).contains(0))
            for index in [0, 500, 999] {
                evaluations.labels = 0
                evaluations.bars = 0
                viewport.scroll(to: index, centered: true)
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(30))
                }
                #expect(SessionTraceRowViewport.range(count: rows.count, rect: viewport.visibleRect).contains(index))
                #expect(evaluations.labels < 200 && evaluations.bars < 200)
            }
        #endif
    }

    @Test func remoteTimelineLoadsWithoutLocalServerDiscovery() async throws {
        var settings = GatewayConnectionSettings()
        settings.mode = .ssh
        settings.sshHost = "gateway.example"
        let model = DockModel(initialSessionID: "remote-trace", loadArchives: false, secondaryGatewaySettings: settings)
        model.isHermesConnected = true
        model.messages = [ChatMessage(role: .user, text: "Remote request")]
        let trace = SessionTraceModel()
        let host = NSHostingView(
            rootView: SessionTraceView(model: model, trace: trace)
                .environment(\.localPreviewDiscoveryVisible, false))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        for _ in 0..<20 where trace.turns.isEmpty {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(trace.connected)
        #expect(trace.turns.first?.title == "Remote request")
    }

    @Test func aVisibleTimelineDoesNotPinTheChatTranscript() {
        let model = DockModel(initialSessionID: "timeline-retention", loadArchives: false)
        model.messages = (0...TranscriptHistoryPaging.conversationRetainedMessageLimit).map {
            ChatMessage(role: .user, text: "Request \($0)")
        }
        let timeline = SessionTraceModel()
        let journal = SessionTraceModel()
        #expect(model.canReleaseTranscriptHistoryAtTail)
        journal.observe(model, readsJournalWorkers: true)
        #expect(model.canReleaseTranscriptHistoryAtTail)
        timeline.observe(model, readsEarlierHistory: true)
        #expect(model.canReleaseTranscriptHistoryAtTail)
        timeline.suspend()
        #expect(model.canReleaseTranscriptHistoryAtTail)
        journal.suspend()
    }

    @Test func liveUpdatesDoNotRescanCompletedHistory() {
        let model = DockModel(initialSessionID: "timeline-performance")
        model.messages = (0..<500).map { index in
            ChatMessage(role: index.isMultiple(of: 2) ? .user : .hermes, text: "Message \(index)")
        }
        let trace = SessionTraceModel()
        trace.update(model)
        let before = trace.historyScanCount
        for index in 0..<5 {
            model.streamingTurnActivity.append(
                ActiveToolCall(
                    id: "call-\(index)", name: "terminal",
                    input: "Synthetic tool", context: "", startedAt: Date(), isComplete: false))
            trace.update(model)
        }
        #expect(trace.historyScanCount == before)
        #expect(trace.turns.last?.toolCount == 5)
        model.messages.insert(ChatMessage(role: .user, text: "Prepended history"), at: 0)
        trace.update(model)
        #expect(trace.historyScanCount == before + 1)
        #expect(trace.turns.first?.title == "Prepended history")
    }

    @Test func aVisibleLongTimelinePublishesTheLatestHistoryAfterPreparation() async throws {
        let model = DockModel(initialSessionID: "timeline-refresh", loadArchives: false)
        model.messages = (0..<480).map { ChatMessage(role: .user, text: "Request \($0)") }
        let trace = SessionTraceModel()
        trace.observe(model)
        defer { trace.suspend() }
        #expect(trace.projectionCount == 0)
        #expect(trace.isLoading)

        model.messages.append(ChatMessage(role: .user, text: "Newest request"))
        for _ in 0..<60 where trace.turns.last?.title != "Newest request" {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(trace.turns.count == 481)
        #expect(trace.turns.last?.title == "Newest request")
        #expect(trace.turns.first?.title == "Request 0")
        #expect(!trace.isLoading)
    }

    @Test func aToolHeavyFirstTurnPreparesOffTheOpeningPath() async throws {
        let model = DockModel(initialSessionID: "tool-history", loadArchives: false)
        let calls = (0..<300).map { index in
            ActiveToolCall(
                id: "call-\(index)", name: "read_file", input: "", context: "", startedAt: .now, isComplete: true)
        }
        model.messages = [
            ChatMessage(role: .user, text: "Inspect the project"),
            ChatMessage(role: .hermes, text: "Review complete", activity: calls),
        ]
        let trace = SessionTraceModel()
        trace.observe(model, readsEarlierHistory: true)
        defer { trace.suspend() }
        #expect(trace.turns.isEmpty && trace.isLoading)
        for _ in 0..<50 where trace.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(trace.turns.first?.toolCount == calls.count)
        #expect(!trace.isLoading)
    }

    @Test func horizontalNavigationKeepsTimelineLabelsAndBarsStable() async throws {
        #if DEBUG
            let start = Date().addingTimeInterval(-8_000)
            let rows = (0..<1_000).map { index in
                SessionTraceRow(
                    id: "row-\(index)", kind: .tool, title: "Tool \(index)",
                    start: start.addingTimeInterval(Double(index) * 8), duration: 1,
                    timing: .runtime, active: index == 999)
            }
            let evaluations = Evaluations()
            let root = SessionTraceCanvas(
                turns: [.init(id: "long", title: "Long request", start: start, rows: rows)],
                connected: false
            )
            .environment(\.conversationRowEvaluation) { name, _ in
                if name == "timeline-label" { evaluations.labels += 1 }
                if name == "timeline-bar" { evaluations.bars += 1 }
            }
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.orderOut(nil) }
            for _ in 0..<40 where evaluations.bars == 0 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            func horizontal(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView,
                    (scroll.documentView?.bounds.width ?? 0) > scroll.contentView.bounds.width
                {
                    return scroll
                }
                return view.subviews.lazy.compactMap(horizontal).first
            }
            let scroll = try #require(horizontal(host))
            // Let the vertical row window settle before testing horizontal-only movement.
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            for x in [0.0, 40_000, 90_000] {
                evaluations.labels = 0
                evaluations.bars = 0
                scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(30))
                }
                #expect(evaluations.labels == 0)
                #expect(evaluations.bars == 0)
            }
        #endif
    }

    @Test func subscriptionsIgnoreUnrelatedUpdatesAndCancelWhileHidden() async throws {
        let model = DockModel(initialSessionID: "timeline-subscriptions")
        model.messages = [ChatMessage(role: .user, text: "Request")]
        let trace = SessionTraceModel()
        trace.observe(model)
        let before = trace.updateCount
        for index in 0..<100 {
            model.isLoadingSessions.toggle()
            model.botLiveSteps["background"] = "Step \(index)"
            model.streamingText.appendPresentation("Chunk \(index)")
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(trace.updateCount == before)
        model.activeToolCalls = [
            ActiveToolCall(
                id: "live", name: "terminal", input: "Synthetic tool",
                context: "", startedAt: Date(), isComplete: false)
        ]
        for _ in 0..<100 where trace.turns.last?.toolCount != 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(trace.turns.last?.toolCount == 1)
        let updated = trace.updateCount
        model.activityPresentationRevision &+= 1
        trace.suspend()
        model.messages.append(ChatMessage(role: .user, text: "While hidden"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(trace.updateCount == updated)
        trace.observe(model)
        #expect(trace.turns.last?.title == "While hidden")
        trace.suspend()
    }

    @Test func clockBoundsMatchFullRowCalculationAndWindowRangesStayBounded() {
        let origin = Date(timeIntervalSince1970: 1_000)
        let turn = SessionTraceTurn(
            id: "t", title: "T", start: origin,
            rows: [
                SessionTraceRow(id: "done", kind: .tool, title: "Done", start: origin, duration: 30, timing: .runtime),
                SessionTraceRow(
                    id: "live", kind: .agent, title: "Live", start: origin.addingTimeInterval(5),
                    timing: .observed, active: true, shift: 10),
            ])
        let bounds = SessionTraceTimeBounds(turn)
        for offset in [0.0, 20, 100] {
            let now = origin.addingTimeInterval(offset)
            let finish = turn.rows.compactMap { $0.finish(at: now) }.max() ?? origin
            #expect(bounds.span(at: now) == max(1, finish.timeIntervalSince(origin)))
        }
        for top in [-100.0, 0, 17_000, 33_900] {
            let range = SessionTraceRowViewport.range(
                count: 1_000,
                rect: CGRect(x: 0, y: top, width: 760, height: 360))
            #expect(range.count <= 34 && range.lowerBound >= 0 && range.upperBound <= 1_000)
        }
        #expect(SessionTraceRowViewport.range(count: 0, rect: .zero).isEmpty)
    }
}
