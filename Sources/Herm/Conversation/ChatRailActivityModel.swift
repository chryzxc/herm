import Combine
import SwiftUI

/// Reuse the sidebar's filtered, coalesced projection; transcript changes never
/// enter this observer. Only a changed aggregate invalidates the badge view.
@MainActor
final class ChatRailActivityModel: ObservableObject {
    @Published private(set) var activity: ChatRailActivity
    private(set) var projectionCount = 1
    private let sidebar: SessionNavSidebarModel
    private let model: DockModel
    private let seenStore: SidebarSessionSeenStore
    private var cancellable: AnyCancellable?

    init(
        model: DockModel, control: ControlCenterModel, store: WorkspaceStore,
        seenStore: SidebarSessionSeenStore = .shared
    ) {
        self.model = model
        self.seenStore = seenStore
        let sidebar = SessionNavSidebarModel.shared(model: model, control: control, store: store)
        self.sidebar = sidebar
        activity = Self.project(sidebar.snapshot, seenStore: seenStore, isConnected: model.isHermesConnected)
        cancellable = Publishers.Merge3(
            sidebar.$snapshot.dropFirst().map { _ in () },
            seenStore.objectWillChange.map { _ in () },
            model.$isHermesConnected.removeDuplicates().dropFirst().map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
    }

    private func refresh() {
        projectionCount += 1
        let next = Self.project(sidebar.snapshot, seenStore: seenStore, isConnected: model.isHermesConnected)
        if next != activity { activity = next }
    }

    private static func project(
        _ snapshot: SessionNavSidebarSnapshot,
        seenStore: SidebarSessionSeenStore, isConnected: Bool
    ) -> ChatRailActivity {
        let sessions = (snapshot.conversations + snapshot.inputs.pinnedSessions).filter {
            // Bot main chats belong to the Bots page, not the Chats badge.
            !$0.isHidden && !BotMentions.mainChatSessionIDs.contains($0.id)
        }
        let automation = Dictionary(
            sessions.map { ($0.id, $0.isAutomationSession) }, uniquingKeysWith: { first, _ in first })
        let statuses = SidebarSessionStatusResolver.statuses(
            for: sessions,
            snapshot: snapshot, seenStore: seenStore,
            fallbackProfileID: snapshot.inputs.profileScopeID
        )
        return ChatRailActivity(
            statuses: statuses.map { id, status in
                status == .unreadComplete && automation[id] == true
                    ? .none : status
            },
            foregroundWorking: snapshot.inputs.activeStatus == .working,
            isConnected: isConnected)
    }
}

struct ChatRailButton: View {
    @StateObject private var source: ChatRailActivityModel
    let isSelected: Bool
    let style: DockThemePalette
    let action: () -> Void

    init(
        model: DockModel, control: ControlCenterModel, store: WorkspaceStore,
        isSelected: Bool, style: DockThemePalette, action: @escaping () -> Void
    ) {
        _source = StateObject(wrappedValue: ChatRailActivityModel(model: model, control: control, store: store))
        self.isSelected = isSelected
        self.style = style
        self.action = action
    }

    private var chatActivity: ChatRailActivity { source.activity }

    var body: some View {
        DockRailButton(title: "Chats", icon: .chatsCircle, isSelected: isSelected, style: style, action: action)
            .modifier(
                RailStatusBadge(
                    title: "Chats", summary: chatActivity.summary,
                    state: chatActivity.isWorking ? .running : nil, unreadCount: chatActivity.unreadCount, style: style)
            )
    }
}

/// Keeps the badge out of the navigation button's layout and hit target.
struct RailStatusBadge: ViewModifier {
    let title: String
    let summary: String
    let state: DockActivityState?
    let unreadCount: Int
    let style: DockThemePalette

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if state != nil || unreadCount > 0 { badge }
            }
            .help(summary.isEmpty ? title : "\(title), \(summary)")
            .accessibilityValue(summary)
    }

    private var badge: some View {
        HStack(spacing: 2) {
            if let state {
                DockActivityIndicator(state: state, role: .compact)
                    .dockPadding(.horizontal, 3)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Capsule().fill(style.sidebarBackground))
                    .overlay(Capsule().strokeBorder(style.secondaryText.opacity(0.3), lineWidth: 0.5))
            }
            if unreadCount > 0 { UnreadCountPill(label: unreadCount > 99 ? "99+" : "\(unreadCount)") }
        }
        .fixedSize(horizontal: true, vertical: false)
        .dockPadding(1)
        .offset(x: 0, y: -6)  // sits above the icon; the rail reserves this room
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
