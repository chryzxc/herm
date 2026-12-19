import AppKit
import SwiftUI
import Testing

@testable import Herm

@Suite(.serialized) @MainActor
struct SessionSidebarStickyHeaderTests {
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
                let labels = ["Collapse Pinned", "Collapse Recents", "Collapse Projects"]
                let scrolls = scrollViews(in: host).filter {
                    ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 100
                }
                var pinned = Set<String>()
                // Each section owns its scroll view. Follow its header through two scroll positions.
                for scroll in scrolls {
                    let clip = scroll.contentView
                    let document = try #require(scroll.documentView)
                    let viewportTop = window.convertToScreen(clip.convert(clip.bounds, to: nil)).maxY
                    var previousY: [String: CGFloat] = [:]
                    for offset in [CGFloat(100), document.bounds.height - clip.bounds.height] {
                        clip.scroll(to: NSPoint(x: 0, y: offset))
                        scroll.reflectScrolledClipView(clip)
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(40))
                        let children = elements(host)
                        for label in labels where !pinned.contains(label) {
                            guard let element = children.first(where: { $0.accessibilityLabel?() == label }),
                                let frame = element.accessibilityFrame?(), frame.height > 0,
                                abs(viewportTop - frame.maxY) < 40
                            else { continue }
                            if let previous = previousY[label], abs(previous - frame.maxY) < 1 {
                                pinned.insert(label)
                                try writeSnapshot(host, name: "\(theme.rawValue)-\(Int(width))-\(label)")
                            }
                            previousY[label] = frame.maxY
                        }
                    }
                }
                #expect(pinned == Set(labels), "Sticky headers at \(theme.rawValue), width \(width): \(pinned)")

                let visibleLabels = Set(elements(host).compactMap { $0.accessibilityLabel?() })
                let sections: Set<String> = ["Expand Unread", "Expand Needs you", "Expand Running", "Expand Archived"]
                #expect(
                    sections.isSubset(of: visibleLabels), "Missing sections: \(sections.subtracting(visibleLabels))")
                try writeSnapshot(host, name: "\(theme.rawValue)-\(appearance.rawValue)-\(Int(width))-Filter sections")
            }
        }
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
