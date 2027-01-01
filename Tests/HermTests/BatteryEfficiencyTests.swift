import AppKit
import CoreServices
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct BatteryEfficiencyTests {
    @Test func quietPanesBackOffAndReturnToFastChecksAfterAnEdit() {
        var delay = WorkspaceRefreshDelay(seconds: 2, maximum: 8)
        let intervals = [true, false, false, false, false, true].map { delay.next(changed: $0) }
        #expect(intervals == [2, 2, 4, 8, 8, 2].map { Duration.seconds($0) })
    }

    /// A composited Bot redraws its face 15 times a second inside its own host. Those ticks must stay
    /// there: escaping once meant re-measuring the whole window on every frame of every working Bot.
    @Test func compositedBotTicksNeverLayOutTheSurroundingWindow() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bot = BotSummary(
            id: "pilot", name: "Pilot", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: false)
        let clock = TickCounter()
        let face = TimelineView(.periodic(from: .now, by: 1 / 15)) { context in
            Canvas { _, _ in }.onChange(of: context.date) { clock.ticks += 1 }
        }
        let cases: [(String, AnyView)] = [
            (
                "notch",
                AnyView(
                    BotNotchFaceMotion(face: AnyView(face), size: 22, mood: .tool, cue: 0, turnSlot: nil))
            ),
            ("status", AnyView(face.botStatusMotion(.working, size: 34))),
            ("working avatar", AnyView(BotWorkingAvatarView(bot: bot, imageData: nil))),
        ]
        for (name, view) in cases {
            let layouts = LayoutCounter()
            let host = NSHostingView(
                rootView: CountingLayout(counter: layouts) { view }.environment(\.dockHostVisible, true))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 120, height: 60), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(500))
            (layouts.count, clock.ticks) = (0, 0)
            try await Task.sleep(for: .seconds(1))
            window.close()
            #expect(layouts.count <= 2, "\(name) laid out its window \(layouts.count) times")
            if name != "working avatar" { #expect(clock.ticks >= 5, "\(name) stopped animating") }
        }
    }

    /// The same promise for every face that brings its own clock, and proof that each still moves.
    @Test(arguments: ["live", "working", "huddle", "ribbon", "stage"])
    func hostedFacesKeepAnimatingWithoutLayingOutTheWindow(_ name: String) async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let previous = DockThemeRuntime.current
        DockThemeRuntime.current = .glass
        defer { DockThemeRuntime.current = previous }
        func bot(_ id: String) -> BotSummary {
            BotSummary(
                id: id, name: id, title: nil, description: nil, model: nil,
                isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: false)
        }
        let view: AnyView
        switch name {
        case "live": view = AnyView(BotAvatarView(bot: bot("pilot"), imageData: nil, mood: .tool, live: true))
        case "working": view = AnyView(BotAvatarView(bot: bot("pilot"), imageData: nil, mood: .thinking))
        case "huddle": view = AnyView(BotHuddle(lead: bot("pilot"), partners: [bot("helper"), bot("relay")]))
        case "ribbon": view = AnyView(GroupChatterRibbon(colors: [.red]))
        default:
            let member = GroupRoom.Member(memberID: "pilot", profile: "pilot", handle: "pilot", displayName: nil)
            view = AnyView(
                GroupReplyStage(
                    replying: [.init(member: member, mood: .thinking)], queued: [], title: "Pilot", detail: nil,
                    onStop: nil, bot: { (bot($0.profile), nil) }, onTapFace: { _ in }))
        }
        let layouts = LayoutCounter()
        let host = NSHostingView(
            rootView: CountingLayout(counter: layouts) { view }.environment(\.dockHostVisible, true))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 90), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        // Other suites share the main thread, so the view can settle late. A real leak is never quiet.
        for _ in 0..<4 {
            layouts.count = 0
            try await Task.sleep(for: .seconds(1))
            if layouts.count <= 2 { break }
        }
        #expect(layouts.count <= 2, "\(name) laid out its window \(layouts.count) times")

        var frames = Set<Data>()
        for _ in 0..<20 {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            frames.insert(try #require(bitmap.tiffRepresentation))
            try await Task.sleep(for: .milliseconds(80))
        }
        #expect(frames.count >= 2, "\(name) stopped animating")
    }

    /// Rows read these from the environment. A fresh but equal value must not run their bodies again.
    @Test func sidebarUpdatesLeaveUnchangedRowsAlone() async throws {
        let suite = "SidebarRows-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults)
        let gateways = GatewayWorkspaces()
        let reminders = SidebarReminders(defaults: defaults)
        let bodies = TickCounter()
        func sidebar(_ title: String, gateway: String) -> some View {
            VStack {
                Text(title)
                SidebarProbeRow(bodies: bodies).equatable()
            }
            .environment(\.sidebarPreview, SidebarPreviewSource(model: model, gateways: gateways))
            .environment(
                \.reminderScope,
                SidebarReminderScope(store: reminders, gateway: gateway, profile: nil, showUndo: { _, _ in }))
        }
        let host = NSHostingView(rootView: sidebar("0", gateway: "one"))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 80)
        // The test host can run rows once more on its first update. Count from the settled view after it.
        for _ in 0..<5 {
            host.rootView = sidebar("warm-up", gateway: "one")
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let initial = bodies.ticks
        #expect(initial > 0)
        for update in 1...5 {
            host.rootView = sidebar("\(update)", gateway: "one")
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(bodies.ticks == initial)
        host.rootView = sidebar("5", gateway: "two")
        host.layoutSubtreeIfNeeded()
        #expect(bodies.ticks > initial)
    }

    @Test func aVisibleBotKeepsItsCompositedWalkOnDeactivation() async throws {
        let previous = DockThemeRuntime.current
        DockThemeRuntime.current = .glass
        defer { DockThemeRuntime.current = previous }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let host = NSHostingView(
            rootView: Color.clear.botStatusMotion(.working, size: 34)
                .environment(\.dockHostVisible, true))
        host.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))

        func artwork(in view: NSView) -> BotFaceHostView? {
            view as? BotFaceHostView ?? view.subviews.lazy.compactMap { artwork(in: $0) }.first
        }
        let layer = try #require(artwork(in: host)?.face.layer)
        let cadence = try #require(layer.animation(forKey: "bot.statusMotion")?.duration)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try await Task.sleep(for: .milliseconds(30))
        #expect(cadence == BotWorkingPose.stridePeriod)
        #expect(layer.animation(forKey: "bot.statusMotion")?.duration == cadence)
    }

    @Test func externalTurnTailDetectsInPlaceEditsAndRejectsUnpagedResponses() {
        func response(_ content: String) -> [String: Any] {
            ["session_id": "fixture", "messages": [["id": 7, "content": content]], "pagination": ["returned": 1]]
        }
        let first = TranscriptHistoryPaging.externalTurnTail(response("one"))
        #expect(first != nil)
        #expect(first == TranscriptHistoryPaging.externalTurnTail(response("one")))
        #expect(first != TranscriptHistoryPaging.externalTurnTail(response("two")))
        #expect(TranscriptHistoryPaging.externalTurnTail(["messages": [["id": 7]]]) == nil)
    }

    @Test func onlyUnambiguousFileBatchesCanBypassRepositoryStatus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await RepositoryService.runGit(path: root.path, arguments: ["init", "-q"]).exitCode == 0)
        try "build/\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let flags = UInt32(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
        let buildOutput = "build/output"
        #expect(
            RepositoryWatchService.change(root: root.path, paths: [root.path + "/" + buildOutput], flags: [flags])
                == .files([buildOutput]))
        #expect(await RepositoryService.watchPathsAreIgnored([buildOutput], in: root.path))
        #expect(!(await RepositoryService.watchPathsAreIgnored([buildOutput, ".gitignore"], in: root.path)))
        #expect(
            RepositoryWatchService.change(root: root.path, paths: [root.path + "/.git/index"], flags: [flags])
                == .rescan)
        #expect(
            RepositoryWatchService.change(
                root: root.path, paths: [root.path + "/" + buildOutput],
                flags: [flags | UInt32(kFSEventStreamEventFlagMustScanSubDirs)])
                == .rescan)
    }

    @Test func hiddenQuotaPollingUsesTheIdleInterval() {
        #expect(EdgeNotchPolling.quotaInterval(workspaceVisible: false, previewExpanded: false) == 300)
        #expect(EdgeNotchPolling.quotaInterval(workspaceVisible: true, previewExpanded: false) == 30)
        #expect(EdgeNotchPolling.quotaInterval(workspaceVisible: false, previewExpanded: true) == 30)
    }

    @Test func visibilityChangesDoNotRestartRecentPullRequestReads() async throws {
        let suite = "herm-pr-reschedule-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = GitHubRepositoryReference(
            owner: "fixture", name: "fixture", webURL: URL(string: "https://github.com/fixture/fixture")!)
        let watched = [WatchedPullRequest(repository: repository, number: 7)]
        defaults.set(try JSONEncoder().encode(watched), forKey: "herm.pr-watches.v1")
        let client = MergedPullRequestFixture(merged: false)
        let store = PullRequestWatchStore(defaults: defaults, client: GitHubClient(transport: client))
        store.start()
        defer { store.stop() }
        for _ in 0..<100 {
            if await client.requests == 5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        for visible in [true, false, true, false] {
            store.setWorkspaceVisible(visible)
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await client.requests
        #expect(requests == 5)
        #expect(store.isPolling && store.watched == watched)
    }

    @Test func mergedLastPullRequestStopsTheWatcher() async throws {
        let suite = "herm-pr-watch-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = GitHubRepositoryReference(
            owner: "fixture", name: "fixture", webURL: URL(string: "https://github.com/fixture/fixture")!)
        let watched = [WatchedPullRequest(repository: repository, number: 7)]
        defaults.set(try JSONEncoder().encode(watched), forKey: "herm.pr-watches.v1")
        let store = PullRequestWatchStore(
            defaults: defaults, client: GitHubClient(transport: MergedPullRequestFixture()))
        store.start()
        defer { store.stop() }
        #expect(store.isPolling)
        for _ in 0..<100 where store.isPolling { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.watched.isEmpty)
        #expect(!store.isPolling)
    }
}

private actor MergedPullRequestFixture: GitHubIssueTransport {
    let merged: Bool
    private(set) var requests = 0

    init(merged: Bool = true) { self.merged = merged }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests += 1
        let url = try #require(request.url)
        let payload: String
        if url.path.hasSuffix("/pulls/7") {
            let sha = String(repeating: "a", count: 40)
            payload = #"{"merged":\#(merged),"head":{"sha":"\#(sha)"}}"#
        } else if url.path.hasSuffix("/check-runs") {
            payload = #"{"check_runs":[]}"#
        } else if url.path.hasSuffix("/status") {
            payload = #"{"state":"success"}"#
        } else {
            payload = "[]"
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(payload.utf8), response)
    }
}

@MainActor private final class TickCounter { var ticks = 0 }

private struct SidebarProbeRow: View, Equatable {
    let bodies: TickCounter
    @Environment(\.sidebarPreview) private var preview
    @Environment(\.reminderScope) private var reminders

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { true }

    var body: some View {
        bodies.ticks += 1
        return Text(preview == nil || reminders == nil ? "missing" : "row")
    }
}

private final class LayoutCounter: @unchecked Sendable { var count = 0 }

private struct CountingLayout: Layout {
    let counter: LayoutCounter

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        counter.count += 1
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}
