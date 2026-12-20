import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
@Suite(.serialized)
struct SessionSidebarScrollInteractionTests {
    @Test func selectingAnotherSessionOnlyInvalidatesRowsWhoseHighlightChanges() throws {
        let session = try #require(ScrollPerformanceFixture.standard.sessions.first)
        let row = { (selection: String?, inPane: Bool) in
            SessionNavSidebarSessionRow(
                session: session, selectedSessionID: selection, sessionStatus: .none,
                style: DockThemePalette(theme: .glass), repositoryName: nil, isPinned: false, isActive: false,
                isDeleting: false, isUpdatingVisibility: false, isRenaming: false, onSelect: { _ in },
                onTogglePin: { _ in }, onRename: { _, _ in false }, isShownInPane: inPane)
        }
        #expect(row("other", false) == row(nil, false))
        #expect(row("other", false) != row(session.id, false))
        #expect(row(session.id, false) == row("other", true))
        #expect(row("other", true) != row("other", false))
    }

    @Test func pinnedHeaderAcceptsClicksWhileRowHitTestingIsPaused() async throws {
        _ = NSApplication.shared
        var headerClicks = 0
        var rowClicks = 0
        let view = HoverPausingScrollView(usesAppKitScrollPhase: true, pausesAllHitTesting: false) {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    Group {
                        Text("Conversation")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { rowClicks += 1 }
                        Color.clear.frame(height: 400)
                    }
                    .dockPauseHitTestingWhileScrolling()
                } header: {
                    Text("Pinned")
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                        .onTapGesture { headerClicks += 1 }
                }
            }
        }
        .frame(width: 300, height: 400)
        let frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        let window = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let scroll = try #require(scrollView(in: host))
        let notifications = NotificationCenter.default

        try click(y: 385, in: window)
        try click(y: 348, in: window)
        #expect(headerClicks == 1)
        #expect(rowClicks == 1)

        notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(50))
        try click(y: 385, in: window)
        try click(y: 348, in: window)
        #expect(headerClicks == 2)
        #expect(rowClicks == 1)

        notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        try await Task.sleep(for: .milliseconds(50))
        try click(y: 348, in: window)
        #expect(rowClicks == 2)
    }

    @Test(arguments: [SessionRailSection.pinned, .recents])
    func repeatedClicksUpdateTheRenderedSection(_ section: SessionRailSection) async throws {
        _ = NSApplication.shared
        let disclosure = SessionSidebarDisclosureState()
        disclosure.binding(for: section, rendered: disclosure.expandedSections.contains(section)).wrappedValue = true
        let view = DisclosureFixture(section: section, disclosure: disclosure)
            .equatable()
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            .frame(width: 300, height: 400)
        let host = DockWindowHostingView(rootView: view)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let document = try #require(scrollView(in: host)?.documentView)
        let expandedHeight = document.frame.height

        for expanded in [false, true, false, true] {
            try click(y: 385, in: window)
            try await Task.sleep(for: .milliseconds(100))
            #expect(disclosure.expandedSections.contains(section) == expanded)
            #expect((document.frame.height >= expandedHeight - 400) == expanded)
        }
    }

    private struct DisclosureFixture: View, Equatable {
        let section: SessionRailSection
        @ObservedObject var disclosure: SessionSidebarDisclosureState

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.section == rhs.section }

        var body: some View {
            let expandedSections = disclosure.expandedSections
            HoverPausingScrollView(pausesAllHitTesting: false) {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach([section, .projects], id: \.self) { item in
                        let expanded = disclosure.binding(for: item, rendered: expandedSections.contains(item))
                        Section {
                            if item == .projects || expanded.wrappedValue {
                                ForEach(0..<24) { _ in Text("Conversation").frame(height: 44) }
                            }
                        } header: {
                            DockSectionHeader(
                                title: item.rawValue.capitalized, isExpanded: expanded,
                                style: DockThemePalette(theme: .clean), isSidebarHeader: true)
                        }
                    }
                }
            }
        }
    }

    private func click(y: CGFloat, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 150, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
