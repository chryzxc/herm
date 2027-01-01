import Foundation

extension SessionInspector {
    enum Section: String, CaseIterable, Identifiable {
        case timeline = "Timeline"
        case terminal = "Terminal"
        case files = "Files"
        case artifacts = "Artifacts"
        case workflows = "Workflows"
        case design = "Design"
        case changes = "Source Control"
        case browser = "Browser"
        case agentScreen = "Agent screen"
        case iosSimulator = "iOS Simulator"
        case androidEmulator = "Android Emulator"
        case talk = "Talk"
        case pullRequests = "Pull Requests"
        case issues = "Issues"
        case diff = "Diff"
        case github = "GitHub"

        /// Opened on demand from the tab picker or a tab request.
        var isOnDemand: Bool {
            self == .workflows || self == .agentScreen || self == .design || self == .iosSimulator
                || self == .androidEmulator || isWorkspace
        }
        /// Session surfaces the host renders (Talk, PRs, Issues).
        var isWorkspace: Bool { self == .talk || self == .pullRequests || self == .issues }

        @MainActor
        func revealTarget(for notification: Notification, primary: DockModel, gatewayChat: DockModel?) -> DockModel? {
            // The gateway composer and its inspector can belong to a different chat than the main dock.
            let owner = self == .agentScreen ? gatewayChat ?? primary : primary
            guard notification.userInfo?["conversation"] as? ObjectIdentifier == ObjectIdentifier(owner) else {
                return nil
            }
            return owner
        }

        static let allClosed = allCases.map(\.rawValue).joined(separator: "|")

        static func restoredClosedTabs(_ saved: InspectorPresentation?, gateway: Bool) -> String {
            guard let saved else { return allClosed }
            // Older gateway inspectors saved the implicit all-open layout as soon as they mounted.
            if gateway, saved.selected == Self.files.rawValue, saved.closed.isEmpty, saved.recentClosed.isEmpty,
                saved.terminalTabs?.isEmpty != false, saved.selectedExtra == nil
            {
                return allClosed
            }
            return saved.closed
        }

        static func open(
            visible: [Self], closed: String, browserOpen: Bool, simulators: [String]
        ) -> [Self] {
            let closed = Set(closed.split(separator: "|").map(String.init))
            return visible.filter {
                if $0.isOnDemand { return simulators.contains($0.rawValue) }
                return $0 == .browser ? browserOpen : !closed.contains($0.rawValue)
            }
        }

        static func gatewaySections(hasSession: Bool, files: Bool, terminal: Bool, screen: Bool = false) -> [Self] {
            [.files, .terminal, .timeline, .artifacts, .agentScreen].filter {
                switch $0 {
                case .files: hasSession && files
                case .terminal: terminal
                case .agentScreen: screen
                default: hasSession
                }
            }
        }

        func gatewayFallback(in open: [Self]) -> Self? {
            if open.contains(self) { return self }
            return open.contains(.timeline) ? .timeline : open.first { $0 != .terminal }
        }

        func localFallback(in open: [Self]) -> Self? {
            if open.contains(self) { return self }
            return open.contains(.timeline) ? .timeline : open.first
        }

        /// A tab Hermes asked to show: the `herm_inspector` receipt's tab, or a `pane.reveal` pane.
        init?(agentTab: String) {
            switch agentTab {
            case "timeline": self = .timeline
            case "artifacts": self = .artifacts
            case "design": self = .design
            case "files": self = .files
            case "changes", "review": self = .changes
            case "diff": self = .diff
            case "terminal": self = .terminal
            case "browser": self = .browser
            case "github": self = .github
            default: return nil
            }
        }

        static func receipt(_ result: String) -> Self? {
            struct Receipt: Decodable {
                let schema: String
                let tab: String
            }
            guard result.utf8.count < 4_096,
                let value = try? JSONDecoder().decode(Receipt.self, from: Data(result.utf8)),
                value.schema == "herm.inspector.v1"
            else { return nil }
            return Self(agentTab: value.tab)
        }

        var id: Self { self }
        var navigationTitle: String {
            switch self {
            case .files: "Explorer"
            case .design: "Canvas"
            case .pullRequests: "Pull requests"
            default: rawValue
            }
        }
        var icon: Ph {
            switch self {
            case .timeline: .chartBarHorizontal
            case .artifacts: .files
            case .workflows: .flowArrow
            case .design: .palette
            case .files: .folder
            case .changes: .gitBranch
            case .diff: .gitDiff
            case .terminal: .terminal
            case .browser: .globe
            case .agentScreen: .monitor
            case .github: .gitPullRequest
            case .iosSimulator, .androidEmulator: .deviceMobile
            case .talk: .waveform
            case .pullRequests: .gitPullRequest
            case .issues: .circleDashed
            }
        }
    }
}

/// Shared entries for the inspector's plus menu and empty grid. Panel-only
/// actions stay separate from persisted inspector sections.
enum SessionInspectorNewTab: Hashable, Identifiable {
    var toolKey: String {
        switch self {
        case .reopenClosed: "reopen"
        case .conversation: "conversation"
        case .section(let section): "section:" + section.rawValue
        case .plugin(let id, _, _): "plugin:" + id
        }
    }
    typealias Section = SessionInspector.Section

    case reopenClosed
    case conversation
    case section(Section)
    case plugin(id: String, name: String, codicon: String? = nil)

    var id: Self { self }

    var title: String {
        switch self {
        case .reopenClosed: "Reopen closed tab"
        case .conversation: "Conversation"
        case .section(let section): section.navigationTitle
        case .plugin(_, let name, _): name
        }
    }

    var pluginCodicon: String? {
        if case .plugin(_, _, let codicon) = self { return codicon }
        return nil
    }

    var icon: Ph {
        switch self {
        case .reopenClosed: .arrowCounterClockwise
        case .conversation: .columnsPlusRight
        case .section(let section): section.icon
        case .plugin: .puzzlePiece
        }
    }

    var cardDetail: String? {
        if case .plugin = self { return "Open this Hermes Desktop plugin pane" }
        return Self.cards.first { $0.entry == self }?.detail
    }

    /// The grid lists the most-used choices first.
    private static let cards: [(entry: Self, detail: String)] = [
        (.section(.talk), "Talk with this session by voice"),
        (.conversation, "Open a session, Bot chat or group chat in split view"),
        (.section(.terminal), "Run commands in your workspace"),
        (.section(.browser), "Open a page or search the web"),
        (.section(.files), "Browse project files"),
        (.section(.design), "Create and edit artboards with this chat"),
        (.section(.changes), "Review repository changes"),
        (.section(.pullRequests), "Browse this repository’s pull requests"),
        (.section(.issues), "Browse this repository’s issues"),
        (.section(.diff), "Review the attached diff"),
        (.section(.github), "Follow the linked pull request or issue"),
        (.section(.workflows), "Build or reuse a chat workflow"),
        (.section(.artifacts), "Explore this session’s outputs"),
        (.section(.timeline), "Inspect session activity"),
        (.section(.agentScreen), "Watch the agent’s desktop or take control"),
        (.section(.iosSimulator), "Run the app in an iOS Simulator"),
        (.section(.androidEmulator), "Run the app in an Android Emulator"),
    ]

    var opensAdditionalInstance: Bool { self == .section(.terminal) || self == .section(.browser) }

    static func menu(visible: [Section], open: [Section], canReopen: Bool, allowsConversation: Bool = true) -> [Self] {
        let entries = visible.map(Self.section)
        let open = Set(open.map(Self.section))
        let anchor: [Self] = (canReopen ? [.reopenClosed] : []) + (allowsConversation ? [.conversation] : [])
        return anchor + entries.filter(\.opensAdditionalInstance)
            + entries.filter { !$0.opensAdditionalInstance && !open.contains($0) }
    }

    static func grid(visible: [Section], open: [Section], allowsConversation: Bool = true) -> [Self] {
        let open = Set(open)
        let closed = Set(visible.filter { !open.contains($0) }.map(Self.section))
        return cards.map(\.entry).filter { ($0 == .conversation && allowsConversation) || closed.contains($0) }
    }

    static func collapsedGrid(_ entries: [Self]) -> [Self] {
        Array(entries.lazy.filter { $0 != .section(.changes) }.prefix(6))
    }
}
