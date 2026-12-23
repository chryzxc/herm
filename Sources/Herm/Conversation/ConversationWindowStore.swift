import CoreGraphics
import Foundation

/// A detached conversation's window, as the registry sees it. AppKit stays in the
/// controller so the registry's rules can be tested without opening windows.
@MainActor
protocol ConversationWindowHandle: AnyObject {
    func focus()
    func close()
    func retitle(_ title: String)
    var attachmentModel: DockModel? { get }
}

extension ConversationWindowHandle {
    var attachmentModel: DockModel? { nil }
}

/// What opening a conversation in its own window does, given where it is shown now.
enum ConversationWindowResolution: Equatable {
    case focusWindow
    case openWindow(leaveMain: Bool, removeFromColumn: Bool)
}

/// Conversations detached into their own floating windows, like tabs torn out of a
/// browser. A conversation lives in one place: while it is detached, the main
/// window and split columns focus its window instead of loading it again.
/// Hermes owns the history; windows are views and are not persisted.
@MainActor
final class ConversationWindowStore: ObservableObject {
    static let shared = ConversationWindowStore()
    nonisolated static let cascadeStep: CGFloat = 24

    @Published private(set) var detachedSessionIDs: Set<String> = []
    var makeWindow: (QuickDestination) -> ConversationWindowHandle
    var gatewayWorkspace: (String) -> SecondaryGatewayWorkspace? = { GatewayWorkspaces.shared.workspace($0) }
    var makeGatewayWindow: (QuickDestination, SecondaryGatewayWorkspace) -> ConversationWindowHandle = { _, _ in
        preconditionFailure("ConversationWindowStore.makeGatewayWindow is not configured")
    }
    /// The conversation the main window shows now; bound by the app delegate.
    var mainSessionID: () -> String? = { nil }
    /// Sessions shown in split columns; bound by the app delegate.
    var columnSessionIDs: () -> Set<String> = { [] }
    var removeFromColumn: (String) -> Void = { _ in }
    private struct PrimaryWindow {
        let scope: ProfileScopedID
        let handle: ConversationWindowHandle
    }
    private var windows: [String: PrimaryWindow] = [:]
    private var gatewayWindows: [GatewaySessionReference: ConversationWindowHandle] = [:]
    /// Every mounted workspace (floating panel and full window) leaves the main chat its own way.
    private var leaveMainHandlers: [UUID: () -> Void] = [:]
    /// Clears the shared main conversation once, however many workspaces are mounted.
    var leaveMain: () -> Void = {}
    /// Main-window actions a detached chat reaches: the quota page, and a new chat at a
    /// worktree carrying the detached composer's draft.
    var showQuota: () -> Void = {}
    var openMainChat: (_ projectPath: String, _ draft: String) -> Void = { _, _ in }
    /// The mounted workspace's router, so a detached chat can forward a message too.
    weak var chatRouter: ChatContextRouter?

    init(makeWindow: @escaping (QuickDestination) -> ConversationWindowHandle = ConversationWindowStore.unconfigured) {
        self.makeWindow = makeWindow
    }

    nonisolated private static func unconfigured(_: QuickDestination) -> ConversationWindowHandle {
        preconditionFailure("ConversationWindowStore.makeWindow is not configured")
    }

    var windowCount: Int { windows.count + gatewayWindows.count }

    func addLeaveMainHandler(_ id: UUID, _ handler: @escaping () -> Void) { leaveMainHandlers[id] = handler }
    func removeLeaveMainHandler(_ id: UUID) { leaveMainHandlers[id] = nil }

    func open(_ destination: QuickDestination) {
        if let reference = destination.gatewaySession {
            openGatewayWindow(destination, reference: reference)
            return
        }
        guard let id = destination.sessionID else { return }
        // A room shown on the Bots page leaves it when its id joins `detachedSessionIDs`.
        switch Self.resolve(
            sessionID: id, mainSessionID: mainSessionID(), columnSessionIDs: columnSessionIDs(),
            detachedSessionIDs: detachedSessionIDs)
        {
        case .focusWindow:
            focus(sessionID: id)
        case .openWindow(let leaveMain, let removeFromColumn):
            if leaveMain {
                self.leaveMain()
                for handler in leaveMainHandlers.values { handler() }
            }
            if removeFromColumn { self.removeFromColumn(id) }
            let window = makeWindow(destination)
            windows[id] = PrimaryWindow(scope: Self.primaryScope(id, profileID: destination.profileID), handle: window)
            detachedSessionIDs.insert(id)
            window.focus()
        }
    }

    private func openGatewayWindow(_ destination: QuickDestination, reference: GatewaySessionReference) {
        guard let gateway = gatewayWorkspace(reference.gatewayID), let paneID = destination.paneID else { return }
        if focus(destination) { return }
        let session = reference.session
        if gateway.panes.hasOpenSession(session.resourceID, profileID: session.profileID) {
            gateway.panes.closeSession(paneID)
        } else if gateway.model.navigationSessionID == session.resourceID,
            gateway.model.sessionProfileID == session.profileID
        {
            gateway.model.newChat(profileID: session.profileID)
        }
        let window = makeGatewayWindow(destination, gateway)
        gatewayWindows[reference] = window
        gateway.panes.detachedSessionIDs.insert(paneID)
        window.focus()
    }

    @discardableResult
    func focus(_ destination: QuickDestination) -> Bool {
        guard let window = window(for: destination) else { return false }
        window.focus()
        return true
    }

    func window(for destination: QuickDestination) -> ConversationWindowHandle? {
        if let reference = destination.gatewaySession { return gatewayWindows[reference] }
        guard let id = destination.sessionID, let window = windows[id],
            window.scope == Self.primaryScope(id, profileID: destination.profileID)
        else { return nil }
        return window.handle
    }

    private static func primaryScope(_ id: String, profileID: String?) -> ProfileScopedID {
        let profile = ProfileScopedID(profileID: profileID, resourceID: id).profileID
        return ProfileScopedID(profileID: profile ?? "default", resourceID: id)
    }

    func windowDidClose(_ destination: QuickDestination, closing: ConversationWindowHandle) {
        guard let reference = destination.gatewaySession else {
            if let id = destination.sessionID { windowDidClose(sessionID: id) }
            return
        }
        guard gatewayWindows[reference] === closing else { return }
        gatewayWindows[reference] = nil
        if let id = destination.paneID {
            gatewayWorkspace(reference.gatewayID)?.panes.detachedSessionIDs.remove(id)
        }
    }

    func closeGatewayWindows(gatewayID: String) {
        let removing = gatewayWindows.filter { $0.key.gatewayID == gatewayID }
        for (key, window) in removing {
            gatewayWindows[key] = nil
            window.close()
        }
        gatewayWorkspace(gatewayID)?.panes.detachedSessionIDs.removeAll()
    }

    func retitle(_ session: HermesSession, gatewayID: String) {
        let reference = GatewaySessionReference(gatewayID: gatewayID, session: session.scopedID)
        gatewayWindows[reference]?.retitle(session.displayTitle)
    }

    @discardableResult
    func focus(sessionID: String) -> Bool {
        guard let window = windows[sessionID]?.handle else { return false }
        window.focus()
        return true
    }

    /// The window closed itself; forget it without closing it again.
    func windowDidClose(sessionID: String) {
        windows[sessionID] = nil
        detachedSessionIDs.remove(sessionID)
    }

    /// Closes a detached window, for example before its session is deleted.
    func close(sessionID: String) {
        guard let window = windows.removeValue(forKey: sessionID) else { return }
        detachedSessionIDs.remove(sessionID)
        window.handle.close()
    }

    /// Keeps titles in step with renames. Session lists are profile-scoped, so a
    /// window whose session is missing from this list is left alone.
    func retitle(from sessions: [HermesSession]) {
        guard !windows.isEmpty else { return }
        for session in sessions {
            guard let window = windows[session.id],
                window.scope == Self.primaryScope(session.id, profileID: session.profileID)
            else { continue }
            window.handle.retitle(session.displayTitle)
        }
    }

    nonisolated static func resolve(
        sessionID: String, mainSessionID: String?, columnSessionIDs: Set<String>, detachedSessionIDs: Set<String>
    ) -> ConversationWindowResolution {
        if detachedSessionIDs.contains(sessionID) { return .focusWindow }
        // Closing a split tab already moves the main conversation on when that tab was active.
        if columnSessionIDs.contains(sessionID) { return .openWindow(leaveMain: false, removeFromColumn: true) }
        return .openWindow(leaveMain: sessionID == mainSessionID, removeFromColumn: false)
    }

    /// A remembered frame is reused while at least half of it is on a connected screen;
    /// otherwise the window opens centered on the pointer's screen, cascading per open window.
    nonisolated static func placement(
        saved: CGRect?, screens: [CGRect], mouse: CGPoint, size: CGSize, cascadeIndex: Int
    ) -> CGRect {
        if let saved, saved.width > 0, saved.height > 0 {
            let visible = screens.reduce(CGFloat(0)) { area, screen in
                let overlap = screen.intersection(saved)
                return area + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
            if visible >= saved.width * saved.height / 2 { return saved }
        }
        let wanted = saved.map(\.size) ?? size
        guard let screen = screens.first(where: { $0.contains(mouse) }) ?? screens.first else {
            return CGRect(origin: .zero, size: wanted)
        }
        let size = CGSize(width: min(wanted.width, screen.width), height: min(wanted.height, screen.height))
        let step = cascadeStep * CGFloat(cascadeIndex)
        var origin = CGPoint(x: screen.midX - size.width / 2 + step, y: screen.midY - size.height / 2 - step)
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }
}
