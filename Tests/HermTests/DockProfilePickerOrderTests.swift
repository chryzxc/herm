import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct DockProfilePickerOrderTests {
    @Test func agentGatewayDisclosuresAreIndependent() {
        var collapsed = Set<String>()
        let state = Binding(get: { collapsed }, set: { collapsed = $0 })
        let first = state.agentGatewayExpanded("first")
        let second = state.agentGatewayExpanded("second")
        #expect(first.wrappedValue && second.wrappedValue)
        first.wrappedValue.toggle()
        #expect(!state.agentGatewayExpanded("first").wrappedValue && second.wrappedValue)
        second.wrappedValue.toggle()
        first.wrappedValue.toggle()
        #expect(first.wrappedValue && !second.wrappedValue)
    }

    @Test func mixedDirectoryRestoresManualOrderAfterSortingAndReloading() throws {
        let suite = "mixed-order-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = profiles(["one", "two"])
        let store = BotFolderStore(defaults: defaults)
        let folder = store.create(name: "Work")
        let room = GroupRoom(id: "room", name: "Team", members: [], updatedAt: Date(timeIntervalSince1970: 10))
        let latest = HermesSession(
            id: "child", profileID: "one", title: "Review", preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: 30), messageCount: 1, source: "desktop")
        func outline(_ sort: ChatListSort) -> BotDirectoryOrder {
            let order = DockProfilePickerOrder(defaults: defaults)
            let items = [BotChatsItem.room(room, room.updatedAt)] + order.ordered(bots).map(BotChatsItem.bot)
            return BotDirectoryOrder(
                sections: BotChatsOrdering.sections(items, folders: store.folders, isSearching: false),
                order: order, gateway: "local", sort: sort, sessions: ["one": [latest]])
        }
        let key = "folder:" + folder
        outline(.manual).move(key, beside: "room:room", after: true, parent: nil, store: store, bots: bots)
        outline(.manual).move("bot:two", beside: key, after: false, parent: nil, store: store, bots: bots)
        let manual = ["room:room", "bot:two", key, "bot:one"]
        #expect(outline(.manual).root.map(\.id) == manual)
        let byDate = outline(.date)
        #expect(byDate.root.map(\.id) == ["bot:one", "room:room", key, "bot:two"])
        byDate.move("room:room", beside: nil, after: true, parent: folder, store: store, bots: bots)
        #expect(outline(.manual).root.map(\.id) == manual)
        #expect(DockProfilePickerOrder(defaults: defaults).ids == ["two", "one"])
        outline(.manual).move("room:room", beside: nil, after: true, parent: folder, store: store, bots: bots)
        #expect(outline(.manual).siblings[folder] == ["room:room"])
        #expect(outline(.date).root.map(\.id) == ["bot:one", key, "bot:two"])
        outline(.manual).move("room:room", beside: key, after: true, parent: nil, store: store, bots: bots)
        #expect(outline(.manual).root.map(\.id) == ["bot:two", key, "room:room", "bot:one"])
    }

    @Test func directoryDropsPlaceAtEdgesAndFileInFolders() throws {
        let suite = "directory-drop-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = profiles(["one", "two"])
        let store = BotFolderStore(defaults: defaults)
        let folder = store.create(name: "Work")
        let directory = BotDirectoryOrder(
            sections: BotChatsOrdering.sections(
                bots.map(BotChatsItem.bot), folders: store.folders, botSections: ["bot:two": folder],
                isSearching: false),
            order: DockProfilePickerOrder(defaults: defaults), gateway: "local", sort: .manual, sessions: [:])
        let header = "folder:" + folder

        #expect(
            directory.drop(.row, on: "bot:one", fraction: 0.4) == .place(beside: "bot:one", after: false, parent: nil))
        #expect(
            directory.drop(.row, on: "bot:two", fraction: 0.6) == .place(beside: "bot:two", after: true, parent: folder)
        )
        #expect(directory.drop(.row, on: header, fraction: 0.5) == .file(folder: folder))
        #expect(directory.drop(.row, on: header, fraction: 0.1) == .place(beside: header, after: false, parent: nil))
        #expect(
            directory.drop(.row, on: BotDirectoryOrder.end, fraction: 0.9)
                == .place(beside: nil, after: true, parent: nil))
        // Folders never nest, and a chat only files into a folder.
        #expect(directory.drop(.folder, on: header, fraction: 0.5) == .place(beside: header, after: true, parent: nil))
        #expect(directory.drop(.folder, on: "bot:two", fraction: 0.5) == nil)
        #expect(directory.drop(.pane, on: "bot:two", fraction: 0.5) == .file(folder: folder))
        #expect(directory.drop(.pane, on: "bot:one", fraction: 0.5) == nil)
    }

    @Test func dropRowsFindAndMarkTheNearestMountedRow() {
        let rows = SidebarDropRows<String>()
        let first = SidebarDropRows<String>.Row()
        let second = SidebarDropRows<String>.Row()
        #expect(rows.hit(5) == nil)
        rows.report(first, id: "first", frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        rows.report(second, id: "second", frame: CGRect(x: 0, y: 44, width: 100, height: 40))
        #expect(rows.hit(30)?.id == "first" && rows.hit(30)?.fraction == 0.75)
        #expect(rows.hit(43)?.id == "second" && rows.hit(43)?.fraction == 0)
        #expect(rows.hit(500)?.fraction == 1)

        rows.mark("first", after: true)
        rows.mark("second")
        #expect(first.after == nil && second.after == false)
        rows.mark(nil)
        #expect(second.after == nil)

        // A stale row leaving must not drop the row that replaced it.
        let replacement = SidebarDropRows<String>.Row()
        rows.report(replacement, id: "first", frame: CGRect(x: 0, y: 90, width: 100, height: 40))
        rows.remove(first, id: "first")
        #expect(rows.hit(100)?.id == "first")
        rows.remove(replacement, id: "first")
        #expect(rows.hit(100)?.id == "second")
    }

    @Test func dropHostRoutesToTheListUnderThePointer() {
        let host = SidebarDropHost()
        let first = SidebarDropHost.Zone(frame: CGRect(x: 0, y: -50, width: 100, height: 100))
        let second = SidebarDropHost.Zone(frame: CGRect(x: 0, y: 50, width: 100, height: 100))
        host.add(first)
        host.add(second)
        #expect(host.zone(at: CGPoint(x: 10, y: 49)) === first)
        #expect(host.zone(at: CGPoint(x: 10, y: 50)) === second)
        #expect(host.zone(at: CGPoint(x: 10, y: 150)) == nil)
        host.remove(second)
        #expect(host.zone(at: CGPoint(x: 10, y: 60)) == nil)
    }

    @Test func agentDirectoryDropsPersistWithinTheirGateway() throws {
        let suite = "agent-directory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = profiles(["one", "two", "three"])
        let order = DockProfilePickerOrder(defaults: defaults)
        let drag = SessionAgentDrag(gateway: "local", id: "one")
        #expect(!drag.drop(on: "two", gateway: "peer", bots: bots, order: order))
        #expect(!drag.drop(on: "one", gateway: "local", bots: bots, order: order))
        #expect(order.ids.isEmpty)
        #expect(drag.drop(on: "three", gateway: "local", bots: bots, order: order))
        #expect(DockProfilePickerOrder(defaults: defaults).ids == ["two", "three", "one"])
        #expect(drag.drop(on: "two", gateway: "local", bots: bots, order: order))
        #expect(order.ids == ["one", "two", "three"])
    }

    /// A held pointer past the top of an overflow list walks the last profile to slot zero
    /// inside one drag, using the real clip's travel rather than repeated pointer events.
    @Test(arguments: [CGFloat(40), CGFloat(50)])
    func heldTopEdgeScrollsLastProfileToFirst(pitch: CGFloat) throws {
        let suite = "profile-edge-drag-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = (0..<19).map { "profile-\($0)" } + ["last"]
        let bots = profiles(ids)
        let order = DockProfilePickerOrder(defaults: defaults)
        let target = DockScrollTarget()
        let token = UUID()
        var drag = DockProfilePickerDrag(token: token, id: "last", start: 19)
        #expect(target.scrollView == nil)
        #expect(!drag.isCurrent(token: token, attachment: target.attachment))
        drag.translation = -pitch - 4
        drag.updateOrder(order, in: bots, pitch: pitch)
        #expect(order.ordered(bots)[18].id == "last", "Pointer-only reorder works before the probe attaches")

        let documentHeight = 20 * pitch + 52
        let scroll = try overflowClip(documentHeight: documentHeight)
        let clip = scroll.contentView
        let probe = NSView()
        target.attach(scroll, from: probe)
        let liftBeforeAttach = drag.liftOffset(at: 18, pitch: pitch)
        drag.bindClip(origin: clip.bounds.minY, attachment: target.attachment)
        drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
        #expect(drag.isCurrent(token: token, attachment: target.attachment))
        #expect(drag.target(pitch: pitch, count: bots.count) == 18)
        #expect(drag.liftOffset(at: 18, pitch: pitch) == liftBeforeAttach)

        drag.translation = -330
        let direction = try #require(DockEdgeAutoscroll.direction(pointer: aboveTop, viewport: viewport))
        #expect(direction == .towardStart)
        drag.updateOrder(order, in: bots, pitch: pitch)
        #expect(drag.slot > 0, "The first slot must initially be unreachable")
        var steps = 0
        while steps < 200, DockEdgeAutoscroll.scrollStep(in: scroll, toward: direction) != 0 {
            drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
            drag.updateOrder(order, in: bots, pitch: pitch)
            steps += 1
        }
        #expect(steps > 40 && steps < 200)
        #expect(clip.bounds.minY == clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -documentHeight)).minY)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart) == 0)
        #expect(drag.slot == 0, "The dragged profile must land first after All")
        let restored = DockProfilePickerOrder(defaults: defaults)
        #expect(restored.ordered(bots).map(\.id) == ["last"] + Array(ids.dropLast()))
    }

    /// Reversing to the bottom edge scrolls the same drag back to the last slot, then stops.
    @Test func reversedEdgeScrollReachesTheLastProfileAndStops() throws {
        let scroll = try overflowClip(documentHeight: 852)
        let clip = scroll.contentView
        var drag = makeDrag(in: clip, translation: -330)
        let end = clip.bounds.minY
        scrollToStart(scroll)
        drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
        #expect(drag.target(pitch: 40, count: 20) == 0)
        drag.translation = 0
        let belowBottom = CGPoint(x: viewport.midX, y: viewport.maxY + 20)
        let direction = try #require(DockEdgeAutoscroll.direction(pointer: belowBottom, viewport: viewport))
        #expect(direction == .towardEnd)
        var steps = 0
        while steps < 200, DockEdgeAutoscroll.scrollStep(in: scroll, toward: direction) != 0 {
            drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
            steps += 1
        }
        #expect(steps > 40 && steps < 200)
        #expect(clip.bounds.minY == end)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardEnd) == 0)
        #expect(drag.target(pitch: 40, count: 20) == 19)
    }

    /// Between the bands nothing moves, and a neighbour's clip keeps its own offset.
    @Test func edgesOnlyMoveTheirOwnClipBetweenTheBands() throws {
        let list = try overflowClip(documentHeight: 852)
        let neighbour = try overflowClip(documentHeight: 852)
        let neighbourOrigin = neighbour.contentView.bounds.minY
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        #expect(DockEdgeAutoscroll.direction(pointer: center, viewport: viewport) == nil)
        #expect(
            DockEdgeAutoscroll.direction(
                pointer: CGPoint(x: viewport.midX, y: viewport.maxY - 2), viewport: viewport) == .towardEnd)
        scrollToStart(list)
        #expect(list.contentView.bounds.minY != neighbourOrigin)
        #expect(neighbour.contentView.bounds.minY == neighbourOrigin)
    }

    @Test func passingEitherSideStopsAutoscroll() {
        let beside = [
            CGPoint(x: viewport.minX - 1, y: aboveTop.y),
            CGPoint(x: viewport.maxX + 1, y: aboveTop.y),
        ]
        for pointer in beside {
            #expect(DockEdgeAutoscroll.direction(pointer: pointer, viewport: viewport) == nil)
        }
    }

    @Test func stationaryTickUpdatesLiftBeforeCrossingSlot() throws {
        let scroll = try overflowClip(documentHeight: 852)
        let clip = scroll.contentView
        var drag = makeDrag(in: clip)
        #expect(drag.liftOffset(at: 19, pitch: 40) == 0)
        let delta = DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart)
        drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
        #expect(delta < 0)
        #expect(drag.target(pitch: 40, count: 20) == 19)
        #expect(drag.liftOffset(at: 19, pitch: 40) == delta)
    }

    @Test func travelIsZeroWithoutScrolling() throws {
        let scroll = try overflowClip(documentHeight: 852)
        let clip = scroll.contentView
        var drag = makeDrag(in: clip, translation: -44)
        drag.trackClip(origin: clip.bounds.minY, isFlipped: clip.isFlipped)
        #expect(drag.liftOffset(at: 19, pitch: 40) == -44)
        #expect(drag.target(pitch: 40, count: 20) == 18)
    }

    /// An unflipped document scrolls the other way, still clamping at AppKit's endpoints.
    @Test func unflippedClipStopsAtBothEnds() {
        let scroll = NSScrollView(frame: viewport)
        scroll.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 852))
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        #expect(!clip.isFlipped)
        let end = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -852)).origin
        let start = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 852)).origin
        clip.scroll(to: end)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardEnd) == 0)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart) > 0)
        clip.scroll(to: start)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart) == 0)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardEnd) < 0)
    }

    @Test func scrollStepReportsZeroWhenClipDoesNotMove() {
        let scroll = NSScrollView(frame: viewport)
        let clip = StationaryClipView(frame: scroll.contentView.frame)
        scroll.contentView = clip
        scroll.documentView = FlippedDocumentView(frame: CGRect(x: 0, y: 0, width: 300, height: 852))
        scroll.layoutSubtreeIfNeeded()
        let origin = clip.bounds.origin
        let requested = clip.bounds.offsetBy(dx: 0, dy: DockEdgeAutoscroll.step)
        #expect(clip.constrainBoundsRect(requested).origin != origin)
        #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardEnd) == 0)
        #expect(clip.bounds.origin == origin)
    }

    @Test func replacedProbeAndOldGestureCannotAffectNewDrag() throws {
        let scroll = try overflowClip(documentHeight: 852)
        let target = DockScrollTarget()
        let oldProbe = NSView()
        let newProbe = NSView()
        target.attach(scroll, from: oldProbe)
        let oldDrag = makeDrag(in: scroll.contentView, attachment: target.attachment)
        target.attach(scroll, from: newProbe)
        #expect(!target.detach(from: oldProbe))
        #expect(oldDrag.isCurrent(token: oldDrag.token, attachment: target.attachment))
        #expect(target.detach(from: newProbe))
        #expect(target.scrollView == nil)
        target.attach(scroll, from: newProbe)
        let newDrag = makeDrag(in: scroll.contentView, attachment: target.attachment)
        #expect(!oldDrag.isCurrent(token: oldDrag.token, attachment: target.attachment))
        #expect(!newDrag.isCurrent(token: oldDrag.token, attachment: target.attachment))
        #expect(newDrag.isCurrent(token: newDrag.token, attachment: target.attachment))
    }

    private var viewport: CGRect { CGRect(x: 0, y: 0, width: 300, height: 360) }
    private var aboveTop: CGPoint { CGPoint(x: viewport.midX, y: viewport.minY - 20) }

    private func makeDrag(
        in clip: NSClipView, translation: CGFloat = 0, attachment: UUID = UUID()
    ) -> DockProfilePickerDrag {
        var drag = DockProfilePickerDrag(token: UUID(), id: "last", start: 19)
        drag.translation = translation
        drag.bindClip(origin: clip.bounds.minY, attachment: attachment)
        return drag
    }

    /// Runs the top-edge steps a held pointer would run until the clip reaches its first row.
    private func scrollToStart(_ scroll: NSScrollView) {
        for _ in 0..<200 {
            if DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart) == 0 { return }
        }
        Issue.record("The clip did not stop at its start")
    }

    /// A picker-sized overflow list, scrolled to its last row.
    private func overflowClip(documentHeight: CGFloat) throws -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 360))
        scroll.hasVerticalScroller = false
        let document = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 300, height: documentHeight))
        scroll.documentView = document
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        let end = clip.isFlipped ? document.frame.maxY : document.frame.minY
        clip.scroll(
            to: clip.constrainBoundsRect(
                NSRect(origin: NSPoint(x: clip.bounds.minX, y: end), size: clip.bounds.size)
            ).origin)
        scroll.reflectScrolledClipView(clip)
        #expect(clip.isFlipped, "The picker's clip draws its document downward")
        #expect(clip.bounds.minY != 0, "The fixture must start scrolled away from its first row")
        return scroll
    }

    /// The picker's SwiftUI scroll view draws its rows from the top, like this document.
    private final class FlippedDocumentView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class StationaryClipView: NSClipView {
        override var isFlipped: Bool { true }
        override func scroll(to newOrigin: NSPoint) {}
    }

    @Test(
        arguments: [CGFloat(180), CGFloat(340)],
        [CGFloat(DockWorkspaceScale.compactTextSize), CGFloat(DockWorkspaceScale.defaultTextSize)])
    func railFitsNarrowViewportAndScrollsWithoutIndicators(height: CGFloat, scale: CGFloat) throws {
        let bots = (0..<20).map { index in
            BotSummary(
                id: "bot-\(index)", name: "Bot \(index)", title: nil, description: nil, model: nil,
                isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: false)
        }
        let rail = DockProfilePickerList(
            bots: bots, order: DockProfilePickerOrder(), style: DockThemePalette(theme: .clean), isRail: true
        ) { bot in
            BotAvatarView(bot: bot, imageData: nil, size: DockBotRailMetrics.avatarSize, animated: false)
                .frame(width: DockBotRailMetrics.rowSize, height: DockBotRailMetrics.rowSize)
        }
        .frame(width: DockBotRailMetrics.width, height: height)
        .environment(\.dockWorkspaceScale, scale)
        let host = NSHostingView(rootView: rail)
        host.frame = NSRect(x: 0, y: 0, width: DockBotRailMetrics.width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.display()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        host.layoutSubtreeIfNeeded()

        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        #expect(!scroll.hasVerticalScroller)
        #expect(scroll.contentView.bounds.width == host.bounds.width)
        #expect(document.frame.width <= scroll.contentView.bounds.width)
        #expect(document.frame.height > scroll.contentView.bounds.height)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    @Test func groupedPickerDragReordersOnlyItsGateway() async throws {
        _ = NSApplication.shared
        let primarySuite = "profile-group-primary-\(UUID().uuidString)"
        let peerSuite = "profile-group-peer-\(UUID().uuidString)"
        let primaryDefaults = try #require(UserDefaults(suiteName: primarySuite))
        let peerDefaults = try #require(UserDefaults(suiteName: peerSuite))
        defer {
            primaryDefaults.removePersistentDomain(forName: primarySuite)
            peerDefaults.removePersistentDomain(forName: peerSuite)
        }
        // Identical profile IDs on different gateways still have independent orders.
        let bots = profiles(["a", "b", "c"])
        let primaryOrder = DockProfilePickerOrder(defaults: primaryDefaults)
        let peerOrder = DockProfilePickerOrder(defaults: peerDefaults)
        let style = DockThemePalette(theme: .clean)
        var selections = 0
        let picker = DockGroupedProfilePicker(style: style) { viewport in
            Text("All bots").frame(height: 38)
            ForEach(0..<2, id: \.self) { index in
                let order = index == 0 ? primaryOrder : peerOrder
                DockProfilePickerList(bots: bots, order: order, style: style, containingViewport: viewport) { bot in
                    Button {
                        selections += 1
                    } label: {
                        Text(bot.name).frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(.dockHover)
                }
            }
        }
        let host = NSHostingView(rootView: picker)
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 300, height: 360),
            styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()

        let clip = try #require(scrollView(in: host)).contentView
        let viewport = clip.convert(clip.bounds, to: nil)
        let start = NSPoint(x: viewport.maxX - 20, y: viewport.maxY - 65)
        let end = NSPoint(x: start.x, y: start.y - 145)
        func send(_ type: NSEvent.EventType, at location: NSPoint) throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        let rowPoint = NSPoint(x: viewport.midX - 14, y: start.y)
        try send(.leftMouseDown, at: rowPoint)
        try send(.leftMouseUp, at: rowPoint)
        #expect(selections == 1)
        try send(.leftMouseDown, at: start)
        try send(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - 8))
        try await Task.sleep(for: .milliseconds(80))
        try send(.leftMouseDragged, at: end)
        try await Task.sleep(for: .milliseconds(80))
        try send(.leftMouseUp, at: end)

        #expect(DockProfilePickerOrder(defaults: primaryDefaults).ordered(bots).map(\.id) == ["b", "c", "a"])
        #expect(peerOrder.ordered(bots).map(\.id) == ["a", "b", "c"])
        #expect(selections == 1)
    }

    @Test(arguments: [Axis.vertical, .horizontal])
    func railKeepsReorderingWhilePointerIsHeldBeyondItsClip(axis: Axis) async throws {
        let horizontal = axis == .horizontal
        _ = NSApplication.shared
        let suite = "profile-rail-drag-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = profiles((0..<12).map { "bot-\($0)" })
        let order = DockProfilePickerOrder(defaults: defaults)
        var selections = 0
        let rail = DockProfilePickerList(
            bots: bots, order: order, style: DockThemePalette(theme: .clean), isRail: true, axis: axis
        ) { bot in
            Button {
                selections += 1
            } label: {
                Text(bot.name)
                    .frame(width: DockBotRailMetrics.rowSize, height: DockBotRailMetrics.rowSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
        }
        .frame(width: horizontal ? 180 : DockBotRailMetrics.width, height: horizontal ? 72 : 180)
        let host = NSHostingView(rootView: rail.frame(width: 200, height: 300))
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 200, height: 300),
            styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()

        let scroll = try #require(scrollView(in: host))
        let clip = scroll.contentView
        let viewport = clip.convert(clip.bounds, to: nil)
        let start =
            horizontal
            ? NSPoint(x: viewport.minX + 6 + DockBotRailMetrics.horizontalItemWidth / 2, y: viewport.midY)
            : NSPoint(x: viewport.midX, y: viewport.maxY - 6 - DockBotRailMetrics.rowSize / 2)
        let outside =
            horizontal
            ? NSPoint(x: viewport.maxX + 20, y: viewport.midY)
            : NSPoint(x: viewport.midX, y: viewport.minY - 20)
        func send(_ type: NSEvent.EventType, at location: NSPoint) throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try send(.leftMouseDown, at: start)
        try send(.leftMouseUp, at: start)
        #expect(selections == 1)
        try send(.leftMouseDown, at: start)
        try send(
            .leftMouseDragged,
            at: horizontal ? NSPoint(x: start.x + 12, y: start.y) : NSPoint(x: start.x, y: start.y - 12))
        try await Task.sleep(for: .milliseconds(80))
        try send(.leftMouseDragged, at: outside)

        for _ in 0..<90 where order.ordered(bots).last?.id != bots.first?.id {
            try await Task.sleep(for: .milliseconds(50))
        }
        try send(.leftMouseUp, at: outside)
        #expect(order.ordered(bots).last?.id == bots.first?.id)
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(bots).last?.id == bots.first?.id)
        if horizontal {
            #expect(clip.bounds.minX > 0)
            #expect(DockEdgeAutoscroll.scrollStep(in: scroll, toward: .towardStart, axis: axis) < 0)
        }
        #expect(selections == 1)
    }

    @Test(arguments: [CGFloat(40), CGFloat(49), CGFloat(50)])
    func dragTranslationPicksTheNearestSlotWithinBounds(pitch: CGFloat) {
        #expect(DockProfilePickerReorder.target(start: 2, translation: 0, pitch: pitch, count: 5) == 2)
        #expect(DockProfilePickerReorder.target(start: 2, translation: pitch / 2 - 1, pitch: pitch, count: 5) == 2)
        #expect(DockProfilePickerReorder.target(start: 2, translation: pitch / 2 + 1, pitch: pitch, count: 5) == 3)
        #expect(DockProfilePickerReorder.target(start: 2, translation: -pitch * 2, pitch: pitch, count: 5) == 0)
        #expect(DockProfilePickerReorder.target(start: 2, translation: -500, pitch: pitch, count: 5) == 0)
        #expect(DockProfilePickerReorder.target(start: 2, translation: 500, pitch: pitch, count: 5) == 4)
        #expect(DockProfilePickerReorder.target(start: 0, translation: 80, pitch: pitch, count: 0) == 0)
    }

    @Test func draggingMovesBeforeOrAfterAndPersists() {
        let suite = "profile-drag-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = profiles(["a", "b", "c"])
        let order = DockProfilePickerOrder(defaults: defaults)
        order.move("a", relativeTo: "c", after: true, in: bots)
        #expect(order.ordered(bots).map(\.id) == ["b", "c", "a"])
        order.move("a", relativeTo: "b", after: false, in: bots)
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(bots).map(\.id) == ["a", "b", "c"])
        order.move("a", relativeTo: "missing", after: false, in: bots)
        order.move("a", relativeTo: "a", after: true, in: bots)
        #expect(order.ordered(bots).map(\.id) == ["a", "b", "c"])
    }

    private func profiles(_ ids: [String]) -> [BotSummary] {
        ids.map { id in
            BotSummary(
                id: id, name: id, title: nil, description: nil, model: nil,
                isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: false)
        }
    }

    @Test func movesAndPersistsWithoutChangingProfiles() {
        let suite = "profile-order-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bots = ["a", "b", "c"].map { id in
            BotSummary(
                id: id, name: id, title: nil, description: nil, model: nil,
                isActive: false, chat: BotChatReference(sessionID: "chat-\(id)", profileID: id),
                worker: BotWorkerReference(sessionID: "worker-\(id)", source: nil, title: nil, lastActive: nil),
                avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: id == "a")
        }
        let order = DockProfilePickerOrder(defaults: defaults)
        order.move("b", by: -1, in: bots)
        #expect(order.ordered(bots).map(\.id) == ["b", "a", "c"])
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(bots) == [bots[1], bots[0], bots[2]])
        order.move("b", by: -1, in: bots)
        #expect(order.ordered([]).isEmpty)
        #expect(order.ordered(bots).map(\.id) == ["b", "a", "c"])
        order.move("b", by: 1, in: bots)
        #expect(order.ordered(bots) == bots)
        order.move("a", by: -1, in: bots)
        order.move("c", by: 1, in: bots)
        order.move("missing", by: 1, in: bots)
        order.move("a", by: 2, in: bots)
        #expect(order.ordered(bots) == bots)
        defaults.set(["c", "c", "missing", ""], forKey: "herm.sidebar.profilePickerOrder")
        let restored = DockProfilePickerOrder(defaults: defaults)
        #expect(restored.ordered(bots).map(\.id) == ["c", "a", "b"])
        #expect(restored.ordered([bots[0], bots[2]]).map(\.id) == ["c", "a"])
        #expect(restored.ordered([]).isEmpty)
        #expect(restored.ordered(bots).map(\.id) == ["c", "a", "b"])
        restored.move("a", by: 1, in: [bots[0]])
        #expect(restored.ordered([bots[0]]) == [bots[0]])
        let hidden = BotSummary(
            id: "hidden", name: "hidden", title: nil, description: nil, model: nil,
            isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: true, hasAvatar: false, isDefault: false)
        #expect(restored.ordered([hidden] + bots) == [bots[2], bots[0], bots[1]])
        defaults.set("not an array", forKey: "herm.sidebar.profilePickerOrder")
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(bots) == bots)
        defaults.set(["c", 42] as [Any], forKey: "herm.sidebar.profilePickerOrder")
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(bots) == bots)
    }

    /// "All gateways" keys the same profile id per gateway, so a remote bot can move above a local one.
    @Test func allGatewaysOrderMovesBotsAcrossGateways() throws {
        let suite = "all-gateways-order-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = BotModeModel()
        let remote = BotModeModel()
        let entries = GatewayBotKey<String>.entries(
            primaryID: "local", primary: (local, profiles(["default", "coder"])),
            gateways: [(id: "vps", gateway: "vps", roster: remote, bots: profiles(["default"]))])
        #expect(entries.map(\.bot.id) == ["default", "coder", "default"])
        #expect(entries.map(\.gateway) == [nil, nil, "vps"])

        let keys = entries.map(\.key)
        let order = DockProfilePickerOrder(defaults: defaults, key: "test.allGateways")
        let remoteKey = GatewayBotKey<String>.id(gatewayID: "vps", botID: "default")
        order.move(remoteKey, relativeTo: keys[0].id, after: false, in: keys)
        let restored = DockProfilePickerOrder(defaults: defaults, key: "test.allGateways").ordered(keys)
        #expect(restored.map(\.id) == [remoteKey] + keys.prefix(2).map(\.id))
        #expect(DockProfilePickerOrder(defaults: defaults).ordered(keys) == keys, "Per-gateway order is untouched")
    }
}
