import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

struct SessionPaneStoreTests {
    @Test func splitTabResolvesAMainChatOnlyInItsOwnProfile() {
        let bots = ["first", "second"].map { profile in
            BotSummary(
                id: profile, name: profile, title: nil, description: nil, model: nil, isActive: false,
                chat: BotChatReference(sessionID: "shared", profileID: profile),
                avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        }
        #expect(BotChatReference.owner(in: bots, sessionID: "shared", profileID: "second") == bots.last)
        #expect(BotChatReference.owner(in: bots, sessionID: "shared", profileID: "other") == nil)
        #expect(BotChatReference.owner(in: bots, sessionID: "shared", profileID: nil) == nil)
        #expect(BotChatReference.owner(in: bots.prefix(1), sessionID: "shared", profileID: nil) == bots.first)
    }

    @Test func remoteGroupMemberNeverUsesAMatchingLocalAvatar() {
        let local = GroupRoom.Member(memberID: "one", profile: "same", handle: "one", displayName: nil)
        let peer = GroupRoom.Member(memberID: "two", profile: "same", handle: "two", displayName: nil, isRemote: true)
        let bot = BotActivityBoardTests.bot(local.profile)
        let images = [bot.id: Data([1])]
        let roster = [bot.id: bot]
        #expect(local.avatar(in: roster, images: images) == BotAvatarSource(bot: bot, imageData: images[bot.id]))
        #expect(peer.avatar(in: roster, images: images) == nil)
        #expect(local.avatar(in: [:], images: images) == nil)
    }

    @Test func dropTargetSplitsASingleColumnBetweenTabAndNewColumn() {
        // One column: the leading half adds a tab, the trailing half opens a second column.
        #expect(SessionPaneStore.dropTarget(x: 100, width: 900, columnCount: 0) == .tab(0))
        #expect(SessionPaneStore.dropTarget(x: 440, width: 900, columnCount: 1) == .tab(0))
        #expect(SessionPaneStore.dropTarget(x: 460, width: 900, columnCount: 1) == .newPanel(1))
        #expect(SessionPaneStore.newColumnZone(columnCount: 3) == 0)
    }

    @Test func dropTargetAddsTabsOrOpensAColumnAtTheTrailingEdge() {
        // Two 450pt columns: the body of either column adds a tab, the last quarter opens a column.
        #expect(SessionPaneStore.dropTarget(x: 200, width: 900, columnCount: 2) == .tab(0))
        #expect(SessionPaneStore.dropTarget(x: 600, width: 900, columnCount: 2) == .tab(1))
        #expect(SessionPaneStore.dropTarget(x: 860, width: 900, columnCount: 2) == .newPanel(2))
        // Three columns is full: every drop adds a tab.
        #expect(SessionPaneStore.dropTarget(x: 880, width: 900, columnCount: 3) == .tab(2))
    }

    @Test func resizingTradesWidthBetweenNeighborsAboveTheMinimum() {
        let even: [CGFloat] = [0.5, 0.5]
        let close = { (lhs: [CGFloat], rhs: [CGFloat]) in zip(lhs, rhs).allSatisfy { abs($0 - $1) < 0.0001 } }
        #expect(close(SessionPaneStore.resized(even, divider: 0, delta: 0.1, minFraction: 0.2), [0.6, 0.4]))
        #expect(close(SessionPaneStore.resized(even, divider: 0, delta: 0.9, minFraction: 0.2), [0.8, 0.2]))
        #expect(SessionPaneStore.resized(even, divider: 1, delta: 0.1, minFraction: 0.2) == even)
        // A stale share list falls back to equal columns.
        #expect(SessionPaneStore.fractions([0.7, 0.3], count: 3).count == 3)
    }

    @Test func dropTargetFollowsResizedColumns() {
        // 900pt split 0.75 / 0.25: x = 600 is still the first column; the last quarter of
        // the 225pt second column opens a new one.
        let shares: [CGFloat] = [0.75, 0.25]
        #expect(SessionPaneStore.dropTarget(x: 600, width: 900, columnCount: 2, fractions: shares) == .tab(0))
        #expect(SessionPaneStore.dropTarget(x: 700, width: 900, columnCount: 2, fractions: shares) == .tab(1))
        #expect(SessionPaneStore.dropTarget(x: 890, width: 900, columnCount: 2, fractions: shares) == .newPanel(2))
    }

    @Test func inspectorFitsOnlyWhenEveryResizedColumnKeepsItsMinimumWidth() {
        let thirds: [CGFloat] = Array(repeating: 1.0 / 3.0, count: 3)
        #expect(SessionPaneStore.canDockInspector(availableColumnWidth: 840, fractions: thirds))
        #expect(!SessionPaneStore.canDockInspector(availableColumnWidth: 839.5, fractions: thirds))
        #expect(!SessionPaneStore.canDockInspector(availableColumnWidth: 900, fractions: [0.4, 0.3, 0.3]))
        #expect(SessionPaneStore.canDockInspector(availableColumnWidth: 1000, fractions: [0.4, 0.3, 0.3]))
    }

    @Test func dropTargetStartsTheNextColumnAfterItsDivider() {
        #expect(SessionPaneStore.dropTarget(x: 450.25, width: 901, columnCount: 2, dividerWidth: 1) == .tab(0))
        #expect(SessionPaneStore.dropTarget(x: 451, width: 901, columnCount: 2, dividerWidth: 1) == .tab(1))
        #expect(SessionPaneStore.dropTarget(x: 788.25, width: 901, columnCount: 2, dividerWidth: 1) == .tab(1))
        #expect(SessionPaneStore.dropTarget(x: 788.5, width: 901, columnCount: 2, dividerWidth: 1) == .newPanel(2))
    }

    @Test func resolveRejectsTheUnsplitPrimaryAndSelectsAnOpenTab() {
        #expect(SessionPaneStore.resolve(sessionID: "a", primaryID: "a", panelTabs: [], target: .newPanel(1)) == nil)
        #expect(
            SessionPaneStore.resolve(sessionID: "a", primaryID: "a", panelTabs: [["b"], ["a"]], target: .tab(0))
                == .select(panel: 1, tab: 0))
    }

    @Test func resolveClampsAndFallsBackToATabWhenFull() {
        #expect(
            SessionPaneStore.resolve(sessionID: "c", primaryID: "a", panelTabs: [], target: .newPanel(9))
                == .newPanel(1))
        #expect(
            SessionPaneStore.resolve(
                sessionID: "d", primaryID: "a", panelTabs: [["a"], ["b"], ["c"]], target: .newPanel(3))
                == .addTab(2))
        #expect(
            SessionPaneStore.resolve(sessionID: "d", primaryID: "a", panelTabs: [["a"], ["b"]], target: .tab(7))
                == .addTab(1))
    }

    @Test func newTabsOpenBesideTheSelectedTab() {
        let tabs = ["a", "b", "c"].map { QuickDestination(sessionID: $0) }
        #expect(SessionPaneStore.tabInsertionIndex(tabs: tabs, selectedID: "a") == 1)
        #expect(SessionPaneStore.tabInsertionIndex(tabs: tabs, selectedID: "c") == 3)
        #expect(SessionPaneStore.tabInsertionIndex(tabs: tabs, selectedID: nil) == 3)
    }

    @Test func dragPayloadRoundTripsToADestination() throws {
        let session = HermesSession(
            id: "s1", profileID: "work", title: "Fix CI", preview: "", startedAt: nil, messageCount: 0,
            source: HermesFeatureIDs.sessionSource)
        let drag = try JSONDecoder().decode(
            SessionPaneDrag.self, from: JSONEncoder().encode(SessionPaneDrag(session: session)))
        #expect(drag.destination.sessionID == "s1")
        #expect(drag.destination.profileID == "work")
        #expect(drag.destination.session?.id == "s1")
    }

    @Test func roomTabsCarryTheirRoomID() {
        let room = QuickDestination(sessionID: QuickDestination.groupRoomPrefix + "r1", title: "Team")
        #expect(room.groupRoomID == "r1")
        #expect(QuickDestination(sessionID: "s1").groupRoomID == nil)
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func droppingGroupOnStandaloneRoomUsesVisibleZones(split: Bool, existingLayout: Bool) async throws {
        let runtime = DockModel(initialSessionID: "base-chat", loadArchives: false, rpcClient: SplitPaneDraftClient())
        let store = SessionPaneStore()
        store.runtime = runtime
        defer {
            store.closeAll()
            runtime.shutdown()
        }
        let room = GroupRoom(id: "first", name: "First", members: [], updatedAt: .now)
        let other = GroupRoom(id: "second", name: "Second", members: [], updatedAt: .now)
        if existingLayout {
            store.open(SessionPaneDrag(room: room).destination, target: .newPanel(1))
        }
        let provider = NSItemProvider()
        provider.register(BotRoomFolderDrag(room: other, gatewayID: nil))
        let source = try #require(SessionPaneDropDelegate.sessionProvider(in: [provider]))
        var adopted = false
        let delegate = SessionPaneDropDelegate(
            store: store, width: 1000, fractions: [], reduceMotion: true, target: .constant(nil),
            standalone: .init(room: room, onAdopted: { adopted = true }))
        let target = delegate.dropTarget(at: split ? 600 : 400)
        #expect(target == (split ? .newPanel(1) : .tab(0)))
        SessionPaneDropDelegate.openSession(from: source, in: store, target: target, standalone: delegate.standalone)
        for _ in 0..<200 where !adopted {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(adopted)
        let originalCount = existingLayout ? 2 : 1
        #expect(store.panels.count == originalCount + (split ? 1 : 0))
        if existingLayout {
            #expect(store.panels.first?.selected?.sessionID == "base-chat")
        }
        #expect(store.activePanel?.selected?.groupRoomID == (split ? room.id : other.id))
        #expect(store.panels.last?.selected?.groupRoomID == other.id)
        #expect(store.panels.flatMap { $0.tabs.compactMap(\.groupRoomID) } == [room.id, other.id])
    }

    @MainActor @Test func pickingAnExistingSessionSplitsBesideTheStandaloneRoom() async throws {
        let runtime = DockModel(initialSessionID: "base-chat", loadArchives: false, rpcClient: SplitPaneDraftClient())
        runtime.isHermesConnected = true
        let store = SessionPaneStore()
        store.runtime = runtime
        defer {
            store.closeAll()
            runtime.shutdown()
        }
        let room = GroupRoom(id: "room", name: "Team", members: [], updatedAt: .now)
        let session = HermesSession(
            id: "existing-chat", title: "Existing chat", preview: "", startedAt: nil, messageCount: 0, source: "")

        #expect(store.open(SessionPaneDrag(session: session), beside: room))
        #expect(store.panels.count == 2)
        #expect(store.activePanel?.selected?.groupRoomID == room.id)
        let split = try #require(store.panels.last)
        #expect(split.selected?.sessionID == session.id)
        store.detachedSessionIDs = ["detached"]
        for id in [session.id, "detached", "absent"] {
            #expect(store.isShowingSession(id) == store.shownSessionIDs.contains(id))
        }
        let conversation = try await loaded(split.chat)
        #expect(conversation.navigationSessionID == session.id)
    }

    @MainActor @Test func switchingTabsRestoresTheDraftAndOwnedImageUntilClosed() async throws {
        let runtime = DockModel(initialSessionID: "base-chat", loadArchives: false, rpcClient: SplitPaneDraftClient())
        runtime.isHermesConnected = true
        let store = SessionPaneStore()
        store.runtime = runtime
        defer {
            store.closeAll()
            runtime.shutdown()
        }
        let first = QuickDestination(sessionID: "draft-chat")
        let second = QuickDestination(sessionID: "other-chat")
        store.open(first, target: .newPanel(1))
        let panel = try #require(store.panels.last)
        let original = try await loaded(panel.chat)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = ImageAttachment(
            image: NSImage(size: CGSize(width: 1, height: 1)), fileURL: url, ownsTemporaryFile: true)
        original.draft = "Unsent draft"
        original.pendingImages = [image]

        store.open(second, target: .tab(1))
        let other = try await loaded(panel.chat)
        #expect(other.draft.isEmpty)
        #expect(other.pendingImages.isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))
        store.select("draft-chat", in: panel.id)
        let restored = try await loaded(panel.chat)
        #expect(restored !== original)
        #expect(restored.draft == "Unsent draft")
        #expect(restored.pendingImages.first?.id == image.id)
        store.closeTab("draft-chat", in: panel.id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor @Test func parkedLayoutReusesOnlyOneProjectionAndRestoresOtherDrafts() async throws {
        let client = SplitPaneDraftClient()
        let runtime = DockModel(initialSessionID: "base-chat", loadArchives: false, rpcClient: client)
        runtime.isHermesConnected = true
        let store = SessionPaneStore()
        store.runtime = runtime
        defer {
            store.closeAll()
            runtime.shutdown()
        }
        store.open(QuickDestination(sessionID: "warm-chat"), target: .newPanel(1))
        store.open(QuickDestination(sessionID: "cold-chat"), target: .newPanel(2))
        let warm = try #require(store.panels.first { $0.selectedID == "warm-chat" })
        let cold = try #require(store.panels.first { $0.selectedID == "cold-chat" })
        let warmModel = try await loaded(warm.chat)
        let coldModel = try await loaded(cold.chat)
        coldModel.draft = "Parked draft"
        store.activate("warm-chat", in: warm.id)
        let reads = client.resumed.filter { $0 == "warm-chat" }.count

        store.showLayout(bots: true)
        #expect(warm.chat.conversation === warmModel)
        #expect(cold.chat.conversation == nil)
        let destination = try #require(warm.selected)
        #expect(!warm.chat.canReuse(destination, runtime: runtime, now: .now + .seconds(31)))
        store.showLayout(bots: false)
        let reloaded = try await loaded(cold.chat)
        #expect(store.focusedProjection === warmModel)
        #expect(client.resumed.filter { $0 == "warm-chat" }.count == reads)
        #expect(reloaded !== coldModel)
        #expect(reloaded.draft == "Parked draft")

        store.showLayout(bots: true)
        runtime.isHermesConnected = false
        runtime.isHermesConnected = true
        store.showLayout(bots: false)
        _ = try await loaded(warm.chat)
        #expect(client.resumed.filter { $0 == "warm-chat" }.count > reads)
    }

    @MainActor private func loaded(_ pane: EdgeQuickConversationModel) async throws -> DockModel {
        let deadline = ContinuousClock.now + .seconds(3)
        while pane.conversation == nil || pane.isLoading, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let model = try #require(pane.conversation)
        try #require(!pane.isLoading && !pane.paneLoadFailed && model.sessionActionsReady)
        return model
    }
}

@MainActor private final class SplitPaneDraftClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var resumed: [String] = []
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "session.resume", let id = params["session_id"] as? String {
            resumed.append(id)
            return ["session_id": id, "session_key": id, "messages": []]
        }
        return [:]
    }
}
