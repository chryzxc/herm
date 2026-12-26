import AppKit
import SwiftUI
import Testing

@testable import Herm

struct OfficeOverviewTests {
    @MainActor @Test func explicitProfileWinsWhenMainAndBotSessionIDsOverlap() {
        func belongsToMain(_ profile: String?) -> Bool {
            OfficeSessionActivity.belongsToMain(
                profile: profile, session: "shared", botIDs: ["worker"], botSessions: ["shared"])
        }
        #expect(belongsToMain("default"))
        #expect(!belongsToMain("worker"))
        #expect(!belongsToMain(nil))
    }

    @Test func missingTitleUsesOnlyTheMatchingProfileAndSession() {
        let session = SessionSummary(
            id: "runtime", title: "Check release", state: "working", preview: nil,
            profileID: "worker", storedSessionID: "stored")
        let activity = OfficeSessionActivity([], sessions: [session])
        let item = BotLiveWork(profileID: "worker", sessionID: "runtime", status: .working)
        #expect(activity.enriched(item).title == "Check release")
        #expect(activity.enriched(item).sessionID == "stored")
        let other = BotLiveWork(profileID: "helper", sessionID: "stored", status: .working)
        #expect(activity.enriched(other).title == nil)
    }

    @Test func gatewayIdentitiesAndHandoffsStayScoped() throws {
        let work = BotLiveWork(profileID: "worker", sessionID: "shared", status: .working, title: "Check build")
        let bot = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [], liveWork: work)
        let first = OfficeGatewayGroup(
            id: "alpha", name: "North", notice: nil, presentations: [bot],
            avatars: ["worker": Data([1])])
        let second = OfficeGatewayGroup(
            id: "beta", name: "South", notice: nil, presentations: [bot],
            avatars: ["worker": Data([2])])
        let left = try #require(first.agents.first)
        let right = try #require(second.agents.first)
        #expect(left.id != right.id)
        #expect(left.faceID == right.faceID)
        #expect(first.images[left.id] == Data([1]))
        #expect(second.images[right.id] == Data([2]))
        #expect(left.matchesOfficeQuery("north"))
        #expect(!right.matchesOfficeQuery("north"))
        #expect(right.matchesOfficeQuery("BUILD"))
        let child = BotLiveWork(profileID: "helper", sessionID: "job", status: .working, originSessionID: "shared")
        let helper = OfficePreviewAgentPresentation(
            id: "helper", name: "Helper", tasks: [], liveWork: child, gatewayID: "alpha")
        #expect(OfficeHandoffLink.make(agents: [right, helper]).isEmpty)
        #expect(OfficeHandoffLink.make(agents: [left, right, helper]) == [.init(from: left.id, to: helper.id)])
    }

    @Test func activeFilterKeepsOtherGatewaysAndAvailabilityDistinct() {
        let item = BotLiveWork(profileID: "worker", status: .blocked, title: "Check results")
        let bots = [
            OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [], liveWork: item),
            OfficePreviewAgentPresentation(id: "helper", name: "Helper", tasks: []),
        ]
        let group = OfficeGatewayGroup(id: "a", name: "North", notice: nil, presentations: bots)
        #expect(group.agents.map { OfficeAgentStatus(agent: $0, isDataCurrent: true).botMood } == [.clarify, .idle])
        #expect(group.filtered(query: "", activeOnly: true)?.agents.map(\.name) == ["Worker"])
        #expect(group.filtered(query: "North", activeOnly: false)?.agents.count == 2)
        #expect(group.filtered(query: "South", activeOnly: false) == nil)
        let offline = OfficeGatewayGroup(id: "b", name: "South", notice: "Offline", presentations: bots)
        #expect(offline.agents.allSatisfy { OfficeAgentStatus(agent: $0, isDataCurrent: true).botMood == .offline })
        #expect(offline.filtered(query: "", activeOnly: true)?.notice == "Offline")
        #expect(offline.filtered(query: "", activeOnly: true)?.agents.isEmpty == true)
    }

    @Test func unavailableGatewayCannotShowOldWorkAsCurrent() throws {
        let work = BotLiveWork(profileID: "worker", status: .working, title: "Old item")
        let agent = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [], liveWork: work)
        let group = OfficeGatewayGroup(id: "one", name: "North", notice: "Offline", presentations: [agent])
        let stale = try #require(group.agents.first)
        #expect(OfficeAgentStatus(agent: stale, isDataCurrent: true) == .stale)
        #expect(!stale.isAtWork)
        #expect(!stale.matchesOfficeQuery("Old item"))
    }

    @MainActor @Test func roomScaleShowsStatusAndStepWithoutFocus() {
        let item = BotLiveWork(profileID: "worker", status: .working, detail: "Checking tests")
        var agent = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [], liveWork: item)
        let bubble = OfficePreviewTaskBubble(frame: .zero)
        bubble.update(agent: agent, reduceMotion: true, isDataCurrent: false)
        bubble.setTier(.overview)
        bubble.setFrameSize(bubble.size(for: .overview))
        bubble.layoutSubtreeIfNeeded()
        let lines = bubble.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        #expect(lines.map(\.stringValue) == ["Worker", "Working", "Checking tests"])
        #expect(lines.allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width })
        // AppKit can truncate the status at its reported intrinsic width.
        let status = lines.first { $0.stringValue == "Working" }
        #expect(status.map { $0.frame.width >= $0.intrinsicContentSize.width + 8 } == true)
        agent.liveWork?.detail = nil
        #expect(agent.workHeadline == "Activity details unavailable")
    }

    @MainActor @Test func gatewayIconLeadsTheNameAndPreservesGatewayInHelp() throws {
        let agent = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [])
        let label = OfficePreviewTaskBubble(frame: .zero)
        for icon in [Ph.desktop, .globe] {
            let group = OfficeGatewayGroup(id: "one", name: "North", notice: nil, icon: icon, presentations: [agent])
            let member = try #require(group.agents.first)
            label.update(agent: member, reduceMotion: true, isDataCurrent: true)
            label.setActivity("Reading")
            label.setTier(.compact)
            label.setFrameSize(label.size(for: .compact))
            label.layoutSubtreeIfNeeded()
            let image = try #require(label.subviews.compactMap { $0 as? NSImageView }.first)
            let name = try #require(label.subviews.compactMap { $0 as? NSTextField }.first)
            #expect(label.content?.gatewayIcon == icon)
            #expect(image.image != nil && !image.isHidden)
            #expect(image.frame.maxX < name.frame.minX)
            #expect(name.stringValue == "Worker · Reading")
            #expect(label.toolTip?.contains("North") == true)
            label.setTier(.dot)
            #expect(image.isHidden)
        }
    }

    @Test func labelsSlideBeforeCollapsingAndRespectEdges() throws {
        let size = CGSize(width: 150, height: 50)
        let area = CGRect(x: 0, y: 0, width: 420, height: 200)
        let first = try #require(
            OfficeLabelLayout.place(
                size: size, above: CGPoint(x: 110, y: 100),
                bounds: area, flipped: true, occupied: []))
        let next = try #require(
            OfficeLabelLayout.place(
                size: size, above: CGPoint(x: 210, y: 100),
                bounds: area, flipped: true, occupied: [first]))
        #expect(!next.intersects(first))
        #expect(next.minX < 210 && next.maxX > 210)
        #expect(next.maxY < 100)
        #expect(
            OfficeLabelLayout.place(size: size, above: .zero, bounds: area, flipped: false, occupied: [area]) == nil)
    }
}

extension OfficeOverviewTests {
    /// Opt in with the same directory as OfficeRenderSnapshotTests. No live gateway is used.
    @MainActor @Test func renderDesk() async throws {
        guard let path = ProcessInfo.processInfo.environment["OFFICE_SNAPSHOT_DIR"] else { return }
        let bots = ["Builder", "Reviewer", "Helper"].map {
            BotSummary(
                id: $0, name: $0, title: nil, description: nil, model: nil, isActive: false,
                chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
                hasAvatar: false, isDefault: false)
        }
        let work = [
            BotLiveWork(
                profileID: "Builder", sessionID: "a", status: .working, title: "Update desktop layout",
                detail: "Running layout tests"),
            BotLiveWork(profileID: "Builder", sessionID: "b", status: .working, title: "Check release notes"),
            BotLiveWork(
                profileID: "Reviewer", sessionID: "c", status: .blocked, title: "Review build",
                detail: "Waiting for approval"),
        ]
        let agents = OfficePreviewSimulation(bots: bots, liveWork: work).agents
        let groups = ["North", "South"].map {
            OfficeGatewayGroup(
                id: $0, name: $0, notice: $0 == "South" ? "Offline" : nil, icon: $0 == "North" ? .desktop : .globe,
                roster: bots, presentations: agents)
        }
        for combined in [false, true] {
            let width: CGFloat = combined ? 364 : 300
            let view = OfficeDeskView(
                tab: .constant(.work), crewQuery: .constant(""), eventFilter: .constant(nil),
                agents: combined ? groups.flatMap(\.agents) : agents, bots: combined ? [] : bots, avatarImages: [:],
                events: [], lanes: [], isKanbanCurrent: true, isOnline: true,
                actions: combined ? OfficeWorkActions() : OfficeWorkActions(openBotChat: { _ in }),
                chats: combined ? nil : AnyView(EmptyView()), gatewayGroups: combined ? groups : [], onFocus: { _ in }
            )
            .frame(width: width, height: 640)
            .background(Color.dockCanvas)
            .background(Color(nsColor: .windowBackgroundColor))
            .dockThemedRoot()
            .environment(\.colorScheme, combined ? .light : .dark)
            try await capture(
                view, width: width, height: 640, light: combined,
                path: path, name: combined ? "gateways" : "work")
        }
        let tools = VStack(alignment: .leading, spacing: 0) {
            ForEach([1, 2], id: \.self) { count in
                OfficeWorkNavigator(
                    groups: OfficeDeskWorkGroups(
                        agents: Array(agents.filter { $0.liveWork != nil }.prefix(count)), kanbanCurrent: true),
                    focused: nil, locate: { _ in }
                ).dockPadding(12)
            }
        }
        .background(Color.dockCanvas)
        .dockThemedRoot()
        try await capture(tools, width: 420, height: 340, light: false, path: path, name: "tools")
    }

    @MainActor private func capture(
        _ view: some View, width: CGFloat, height: CGFloat, light: Bool, path: String, name: String
    ) async throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
