import AppKit
import SwiftUI
import Testing

@testable import Herm

@Suite(.serialized) @MainActor
struct SessionSidebarStickyHeaderTests {
    @Test func activityBannersGrowDownFromSearchWithoutEnteringTheToolbar() async throws {
        _ = NSApplication.shared
        var firstTop: CGFloat?
        for count in [1, 4, 12] {
            var frames: [Int: CGRect] = [:]
            let pane = Color.clear.frame(width: 300, height: 240)
                .sessionActivityBanners {
                    ForEach(0..<count, id: \.self) { index in
                        Text("Agent \(index) is running").frame(height: 26)
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named("session"))
                            } action: {
                                frames[index] = $0
                            }
                    }
                }
                .coordinateSpace(name: "session")
            let host = NSHostingView(rootView: pane)
            host.setFrameSize(host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(2)
            while frames.count < count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let top = try #require(frames[0]?.minY)
            if let firstTop { #expect(top == firstTop) }
            firstTop = top
            var bottom: CGFloat = 0
            for index in 0..<count {
                let frame = try #require(frames[index])
                #expect(frame.minY >= bottom)
                if count <= 4 { #expect(frame.maxY <= 240) }
                bottom = frame.maxY
            }
        }
    }

    @Test func headersStayAtTheScrollViewportAcrossThemesAndWidths() async throws {
        let app = NSApplication.shared
        let oldAccessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        let oldTheme = DockThemeRuntime.current
        let oldAppearance = app.appearance
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer {
            app.appearance = oldAppearance
            app.setValue(oldAccessibility, forKey: "accessibilityEnhancedUserInterface")
            DockThemeRuntime.current = oldTheme
            DockThemeRuntime.revision &+= 1
        }
        let suite = "StickySidebar.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Inbox pins its header controls. All has a separate collapsible Pinned section.
        defaults.set(SessionNavQueue.ChatLayout.all.rawValue, forKey: "herm.chatLayout")
        // Exercise every optional header, including the sections hidden by default.
        defaults.set(0, forKey: "herm.sessions.hiddenSidebarOptions")
        let client = StickySidebarRPC()
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer { model.shutdown() }
        model.sessions = (0..<36).map { index in
            HermesSession(
                id: "session-\(index)", title: "Conversation \(index)", preview: "Saved conversation preview",
                startedAt: nil, messageCount: 2, source: "cli")
        }
        model.sessionProjectionState = .ready(model.sessions)
        model.pinnedSessions = Array(model.sessions.prefix(12))
        let control = ControlCenterModel()
        control.projects = (0..<18).map { index in
            ProjectSummary(
                id: "project-\(index)", name: "Project \(index)", repoCount: 0, sessionCount: 0,
                sessionIDs: [], preview: nil, isActive: false)
        }
        let navigation = SessionNavigationState()
        // A previously expanded Pinned section must not reappear after upgrading.
        navigation.sidebarDisclosure.binding(for: .pinned, rendered: false).wrappedValue = true
        navigation.hasRequestedSessionIndex = true
        navigation.recentSessionLimits[.conversations] = 40
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
        defer { try? FileManager.default.removeItem(at: storeURL) }
        let store = WorkspaceStore(fileURL: storeURL)
        let bots = BotModeModel()
        let updates = HermesUpdateService()
        let themes: [(DockThemeID, NSAppearance.Name)] = [
            (.clean, .aqua), (.storm, .darkAqua), (.glass, .aqua), (.glass, .darkAqua), (.mono, .darkAqua),
        ]
        for (theme, appearance) in themes {
            app.appearance = NSAppearance(named: appearance)
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            let themeStore = DockThemeStore(defaults: defaults)
            themeStore.selectedThemeID = theme
            for width: CGFloat in [300, 420] {
                let root = SessionNavQueue(
                    model: model, botMode: bots, workspaceStore: store, controlCenter: control,
                    agentUpdateService: updates, navigationState: navigation, dockThemeStore: themeStore,
                    sessionPendingDeletion: .constant(nil), activeSessionID: nil, activeGlobalTab: nil,
                    isArtifactsActive: false, isPullRequestsActive: false, isIssuesActive: false,
                    onNewConversation: { _ in }, onSelectSession: { _ in }, onSelectTask: { _ in },
                    onOpenGlobal: { _ in },
                    onOpenArtifacts: {}, onOpenBotChat: { _, _ in },
                    onOpenPullRequests: {}, onOpenIssues: {}, showsFullscreenToggle: false, isFullscreen: false,
                    onFullscreenToggle: {}, onSelectProfile: { _ in }
                )
                .frame(width: width, height: 480)
                .defaultAppStorage(defaults)
                .environment(\.dockHostVisible, false)
                .background(Color.dockOpaqueCanvas)
                .dockThemedRoot()
                let host = NSHostingView(rootView: root)
                host.frame = NSRect(x: 0, y: 0, width: width, height: 480)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                #expect(!elements(host).contains { $0.accessibilityLabel?() == "Session filter" })
                let disclosureLabels = ["Expand Pinned", "Collapse Pinned"]
                #expect(!elements(host).contains { disclosureLabels.contains($0.accessibilityLabel?() ?? "") })
                func viewMenuFrame() throws -> CGRect {
                    let menu = try #require(elements(host).first { $0.accessibilityIdentifier?() == "sidebar.view" })
                    #expect(menu.accessibilityLabel?() == "Chat view")
                    return try #require(menu.accessibilityFrame?())
                }
                let initial = try viewMenuFrame()
                let pin = try #require(elements(host).first { $0.accessibilityLabel?() == "Pinned" })
                let pinFrame = try #require(pin.accessibilityFrame?())
                #expect(initial.maxX <= pinFrame.minX && abs(initial.midY - pinFrame.midY) < 1)
                #expect(!elements(host).contains { ($0.accessibilityIdentifier?() ?? "").hasPrefix("sidebar.tab.") })
                let scroll = try #require(
                    scrollViews(in: host).first {
                        ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 100
                    })
                let clip = scroll.contentView
                let document = try #require(scroll.documentView)
                // Accessibility traversal above can materialize lazy rows. Let AppKit commit
                // the resulting document geometry before the first programmatic scroll.
                var previousSize = CGSize.zero
                var stableFrames = 0
                for _ in 0..<30 {
                    host.layoutSubtreeIfNeeded()
                    scroll.tile()
                    let size = document.bounds.size
                    stableFrames = size == previousSize && size.height > clip.bounds.height + 100 ? stableFrames + 1 : 0
                    previousSize = size
                    if stableFrames >= 3 { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                try #require(stableFrames >= 3)
                let viewportTop = window.convertToScreen(clip.convert(clip.bounds, to: nil)).maxY
                #expect(initial.height > 0 && initial.minY >= viewportTop - 1)
                // Lazy rows refine the document height as they enter the viewport.
                // Advance a page at a time using the current scroll range.
                for step in 0..<20 {
                    let bottom = document.bounds.height - clip.bounds.height
                    let offset = min(bottom, clip.bounds.minY + (step == 0 ? 100 : clip.bounds.height))
                    clip.scroll(to: NSPoint(x: 0, y: offset))
                    scroll.reflectScrolledClipView(clip)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(40))
                    #expect(
                        clip.bounds.minY > 0,
                        "\(theme.rawValue) \(appearance.rawValue) width=\(width) step=\(step) target=\(offset) clip=\(clip.bounds) document=\(document.bounds)"
                    )
                    let current = try viewMenuFrame()
                    #expect(abs(current.maxY - initial.maxY) < 1)
                    if abs(clip.bounds.maxY - document.bounds.height) < 1 { break }
                }

                let visibleLabels = Set(elements(host).compactMap { $0.accessibilityLabel?() })
                let sections: Set<String> = ["Expand Unread", "Expand Running", "Expand Archived"]
                #expect(
                    sections.isSubset(of: visibleLabels), "Missing sections: \(sections.subtracting(visibleLabels))")
                try writeSnapshot(host, name: "\(theme.rawValue)-\(appearance.rawValue)-\(Int(width))-Filter sections")
                if theme == .storm && width == 300 {
                    let filter = try #require(elements(host).first { $0.accessibilityLabel?() == "Pinned" })
                    #expect(filter.accessibilityPerformPress?() == true)
                    try await Task.sleep(for: .milliseconds(150))
                    host.layoutSubtreeIfNeeded()
                    let labels = elements(host).compactMap { $0.accessibilityLabel?() }
                    #expect(labels.contains { $0.contains("Conversation 0") })
                    #expect(!labels.contains { disclosureLabels.contains($0) || $0 == "Collapse Recents" })
                    try writeSnapshot(host, name: "Pinned-filter")
                }
            }
        }
    }

    @Test func attentionAndSessionRowsKeepTheirHeightAcrossWidths() async throws {
        let app = NSApplication.shared
        let oldAccessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(oldAccessibility, forKey: "accessibilityEnhancedUserInterface") }
        let oldTheme = DockThemeRuntime.current
        let oldAppearance = app.appearance
        defer {
            app.appearance = oldAppearance
            DockThemeRuntime.current = oldTheme
            DockThemeRuntime.revision &+= 1
        }
        let bot = BotSummary(
            id: "editor", name: "Editor", title: nil, description: nil, model: nil, provider: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
            hasAvatar: false, isDefault: false)
        let states: [SidebarSessionStatus] = [.working, .needsApproval, .failed, .none]
        let titles = [
            "Review the release checklist", "Publish the documentation update", "Check build logs", "Plan next steps",
        ]
        var heights: [CGFloat] = []
        for width in [CGFloat(300), 420] {
            let theme: DockThemeID = width == 300 ? .storm : .clean
            app.appearance = NSAppearance(named: width == 300 ? .darkAqua : .aqua)
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            let style = DockThemePalette(theme: theme)
            let root = VStack(spacing: 0) {
                SessionAttentionSection(
                    count: 2, expanded: .constant(true), style: style,
                    nextDecision: DockIconButton(icon: .arrowRight, label: "Next decision", size: 24, style: style) {}
                ) {
                    SessionAttentionRow(
                        title: titles[1], reason: "Approval", owner: "Editor · Home Linux Server", bot: bot,
                        avatar: nil, style: style, open: {})
                    SessionAttentionRow(
                        title: titles[0], reason: "Question", owner: bot.name, bot: bot,
                        avatar: nil, style: style, open: {})
                }
                ForEach(states.indices, id: \.self) { index in
                    let session = HermesSession(
                        id: "fixture-\(index)", title: titles[index],
                        preview: "Review the latest changes before publishing",
                        startedAt: nil, updatedAt: Date().addingTimeInterval(-120), messageCount: 2,
                        source: index == 1 ? "cron" : "desktop")
                    SessionNavSidebarSessionRow(
                        session: session, selectedSessionID: index == 0 ? session.id : nil,
                        sessionStatus: states[index],
                        style: style, repositoryName: index == 1 ? "Manual" : nil, isPinned: false, isActive: false,
                        isDeleting: false, isUpdatingVisibility: false, isRenaming: false, onSelect: { _ in },
                        onTogglePin: { _ in }, onRename: { _, _ in false }, ownerBot: index == 3 ? nil : bot,
                        gatewayName: index == 3 ? nil : "Remote workspace")
                }
                .padding(.horizontal, 6)
            }
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dockHostVisible, false)
            .background(Color.dockOpaqueCanvas)
            .dockThemedRoot()
            let host = NSHostingView(rootView: root)
            host.setFrameSize(host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            #expect(elements(host).contains { $0.accessibilityLabel?() == "Next decision" })
            heights.append(host.fittingSize.height)
            #expect(host.fittingSize.width == width)
            try writeSnapshot(host, name: "session-rows-\(Int(width))")
        }
        #expect(heights[0] == heights[1])
    }

    private func writeSnapshot(_ host: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["SIDEBAR_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let filename = name.replacingOccurrences(of: " ", with: "-") + ".png"
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(filename))
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func elements(_ element: AnyObject) -> [AnyObject] {
        [element] + (element.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
    }
}

@MainActor
private final class StickySidebarRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
}
