import AppKit
import SwiftUI
import Testing

@testable import Herm

/// Profiles the Chats overview the way the sidebar builds it: three scrolling sections
/// in `SessionSidebarSectionStack`. Opt in with HERM_SCROLL_PROFILE=1.
@MainActor @Suite(.serialized)
struct SessionSidebarListPerformanceTests {
    @MainActor private final class Counter {
        static var bodies = 0
        static func count() -> Bool {
            bodies += 1
            return true
        }
    }

    private struct CountedRow: View {
        let session: HermesSession

        var body: some View {
            let _ = Counter.count()
            SessionNavSidebarSessionRow(
                session: session, selectedSessionID: nil, sessionStatus: .none,
                style: DockThemePalette(theme: DockThemeRuntime.current), repositoryName: nil,
                isPinned: false, isActive: false, isDeleting: false,
                isUpdatingVisibility: false, isRenaming: false, onSelect: { _ in },
                onTogglePin: { _ in }, onRename: { _, _ in false })
        }
    }

    private struct Overview: View {
        let usesSectionStack: Bool
        let sessions: [HermesSession]

        var body: some View {
            Group {
                if usesSectionStack {
                    SessionSidebarSectionStack { sections }
                } else {
                    VStack(spacing: 0) { sections.frame(height: 260) }
                }
            }
            .frame(width: 300, height: 800)
            .dockThemedRoot()
        }

        @ViewBuilder private var sections: some View {
            ForEach(0..<3, id: \.self) { index in
                SessionSidebarOverviewSection(expanded: true) {
                    ForEach(sessions) { CountedRow(session: $0) }
                } header: {
                    Text("Section \(index)")
                }
            }
        }
    }

    private struct PlainRow: View {
        let session: HermesSession

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle).lineLimit(1)
                Text(session.displayPreview ?? "").lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        }
    }

    /// Eager mount of `count` rows: the per-row cost a lazy list pays as each row scrolls in.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1"))
    func profileRowMount() async throws {
        _ = NSApplication.shared
        let base = Array(ScrollPerformanceFixture.standard.sessions.prefix(200))
        // Every row carrying a model shows its provider badge.
        let modelled = base.map { $0.withModelName("claude-sonnet-4-5") }
        for pass in 0..<5 {
            for (plain, model) in [(false, false), (false, true), (true, false)] {
                let sessions = model ? modelled : base
                let started = DispatchTime.now().uptimeNanoseconds
                let root = VStack(spacing: 0) {
                    ForEach(sessions) { session in
                        if plain { PlainRow(session: session) } else { CountedRow(session: session) }
                    }
                }
                .frame(width: 300)
                .dockThemedRoot()
                let host = DockWindowHostingView(rootView: root)
                host.sizingOptions = []
                host.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                let total = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                window.orderOut(nil)
                print(
                    "row_mount pass=\(pass) plain=\(plain) model=\(model) rows=\(sessions.count) total_ms=\(total) per_row_us=\(total * 1000 / Double(sessions.count))"
                )
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1"))
    func profileOverviewSections() async throws {
        _ = NSApplication.shared
        let sessions = ScrollPerformanceFixture.standard.sessions
        for stack in [true, false, true, false] {
            Counter.bodies = 0
            let started = DispatchTime.now().uptimeNanoseconds
            let host = DockWindowHostingView(rootView: Overview(usesSectionStack: stack, sessions: sessions))
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let firstLayout = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let mounted = Counter.bodies

            func scrollViews(in view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
            }
            let scroll = try #require(scrollViews(in: host).first)
            let document = try #require(scroll.documentView)
            let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
            Counter.bodies = 0
            var steps: [Double] = []
            for step in 0..<120 {
                let begin = DispatchTime.now().uptimeNanoseconds
                let top = min(maximum, CGFloat(step < 60 ? step : 120 - step) * 24)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? top : maximum - top))
                scroll.reflectScrolledClipView(scroll.contentView)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                steps.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000)
                try await Task.sleep(for: .milliseconds(8))
            }
            let sorted = steps.sorted()
            print(
                "sidebar_overview stack=\(stack) first_layout_ms=\(firstLayout) mounted_rows=\(mounted) scroll_rows=\(Counter.bodies) p50_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) max_ms=\(sorted.last ?? 0)"
            )
        }
    }

    private struct AgentRoster: View {
        let directory: BotDirectoryOrder
        let sections: (folders: [BotFolderSection], loose: [BotChatsItem])
        let folders: BotFolderStore
        let bots: [BotSummary]
        let avatars: Bool

        var body: some View {
            SessionSidebarSectionScroll {
                BotFolderRoster(
                    folders: folders, gatewayID: nil, visibleBots: bots,
                    style: DockThemePalette(theme: DockThemeRuntime.current), sections: sections,
                    directory: directory, renameRequest: .constant(nil)
                ) { item in
                    let _ = Counter.count()
                    if case .bot(let bot) = item {
                        HStack(spacing: 10) {
                            if avatars {
                                BotAvatarView(bot: bot, imageData: nil, size: 36, animatesToolRing: true, mood: .happy)
                            }
                            Text(bot.name).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                }
            }
            .frame(width: 300, height: 800)
            .dockThemedRoot()
        }
    }

    /// The Agents & Groups roster inside the sidebar scroll: how many rows mount, and the
    /// cost of each scroll step with and without reorder drop targets and avatars.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1"))
    func profileAgentRoster() async throws {
        _ = NSApplication.shared
        let suite = "agent-roster-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = (0..<150).map { index in
            BotSummary(
                id: "agent-\(index)", name: "Agent \(index)", title: nil, description: nil, model: nil,
                isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
                hasAvatar: false, isDefault: false)
        }
        let store = BotFolderStore(defaults: defaults)
        let order = DockProfilePickerOrder(defaults: defaults)
        let sections = BotChatsOrdering.sections(bots.map(BotChatsItem.bot), folders: store.folders, isSearching: false)
        for pass in 0..<2 {
            for (sort, avatars) in [(ChatListSort.manual, false), (.date, false), (.manual, true), (.date, true)] {
                let directory = BotDirectoryOrder(
                    sections: sections, order: order, gateway: "local", sort: sort, sessions: [:])
                Counter.bodies = 0
                let host = DockWindowHostingView(
                    rootView: AgentRoster(
                        directory: directory, sections: sections, folders: store, bots: bots, avatars: avatars))
                host.sizingOptions = []
                host.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
                let mounted = Counter.bodies
                func scrollViews(in view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
                }
                let scroll = try #require(scrollViews(in: host).first)
                let document = try #require(scroll.documentView)
                let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
                Counter.bodies = 0
                var steps: [Double] = []
                for step in 0..<120 {
                    let begin = DispatchTime.now().uptimeNanoseconds
                    let top = min(maximum, CGFloat(step < 60 ? step : 120 - step) * 40)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? top : maximum - top))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    steps.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000)
                    try await Task.sleep(for: .milliseconds(8))
                }
                let sorted = steps.sorted()
                print(
                    "agent_roster pass=\(pass) sort=\(sort) avatars=\(avatars) mounted=\(mounted) scroll_bodies=\(Counter.bodies) p50_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) max_ms=\(sorted.last ?? 0)"
                )
            }
        }
    }

    /// The real Agents & Groups directory: agents with two child sessions each.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1"))
    func profileAgentDirectory() async throws {
        _ = NSApplication.shared
        let suite = "agent-directory-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = (0..<60).map { index in
            BotSummary(
                id: "agent-\(index)", name: "Agent \(index)", title: nil, description: "Agent role \(index)",
                model: nil, isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: false)
        }
        let sessions = bots.flatMap { bot in
            (0..<2).map { index in
                HermesSession(
                    id: bot.id + "-\(index)", profileID: bot.id, title: "Review \(index)", preview: "Preview",
                    startedAt: nil, updatedAt: Date(timeIntervalSince1970: 1_000 + Double(index)), messageCount: 4,
                    source: "desktop")
            }
        }
        let roster = BotModeModel()
        let runtime = DockModel(loadArchives: false)
        defer { runtime.shutdown() }
        let source = GatewayBotListSource(gatewayID: nil, name: "Primary", isLocal: true, bots: roster)
        let style = DockThemePalette(theme: DockThemeRuntime.current)
        for pass in 0..<2 {
            for children in [true, false] {
                let directory =
                    SessionAgentDirectory(
                        order: DockProfilePickerOrder(defaults: defaults), sort: .manual, gateway: nil,
                        runtime: runtime,
                        roster: roster, bots: bots, sessions: sessions, scope: nil, showsGatewayHeader: false,
                        prefix: source.id, source: source, folders: BotFolderStore(defaults: defaults), query: "",
                        renameRequest: .constant(nil), selectedRoomID: nil, panes: SessionPaneStore(),
                        openRoom: { _ in }, selectedID: nil, style: style, isExpanded: .constant(true),
                        collapsed: .constant([]), limits: .constant([:]), open: { _ in }, create: { _ in },
                        row: { session in
                            if children {
                                SessionNavSidebarSessionRow(
                                    session: session.withModelName("claude-sonnet-4-5"), selectedSessionID: nil,
                                    sessionStatus: .none, style: style, repositoryName: "Project", isPinned: false,
                                    isActive: false, isDeleting: false,
                                    isUpdatingVisibility: false, isRenaming: false, onSelect: { _ in },
                                    onTogglePin: { _ in }, onRename: { _, _ in false },
                                    ownerBot: bots.first)
                            }
                        })
                let view = SessionSidebarSectionScroll { directory }
                    .frame(width: 300, height: 800)
                    .dockThemedRoot()
                    .environment(\.dockHostVisible, true)
                let host = DockWindowHostingView(rootView: view)
                host.sizingOptions = []
                host.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                func scrollViews(in view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
                }
                let scroll = try #require(scrollViews(in: host).first)
                let document = try #require(scroll.documentView)
                let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
                var steps: [Double] = []
                for step in 0..<120 {
                    let begin = DispatchTime.now().uptimeNanoseconds
                    let top = min(maximum, CGFloat(step < 60 ? step : 120 - step) * 40)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? top : maximum - top))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    CATransaction.flush()
                    steps.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000)
                    try await Task.sleep(for: .milliseconds(8))
                }
                let sorted = steps.sorted()
                print(
                    "agent_directory pass=\(pass) children=\(children) height=\(document.bounds.height) p50_ms=\(sorted[sorted.count / 2]) p95_ms=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) max_ms=\(sorted.last ?? 0)"
                )
            }
        }
    }
}
