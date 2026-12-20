import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SessionInspectorTabsTests {
    @Test func screenIsOnDemandAndReusesOnePanelTab() {
        typealias Section = SessionInspector.Section
        let available = Section.gatewaySections(hasSession: true, files: false, terminal: false, screen: true)
        #expect(available.contains(.agentScreen))
        #expect(!Section.gatewaySections(hasSession: true, files: false, terminal: false).contains(.agentScreen))
        let opened = [Section.agentScreen.rawValue]
        #expect(
            Section.open(visible: available, closed: "", browserOpen: false, simulators: []).contains(.agentScreen)
                == false)
        #expect(
            Section.open(visible: available, closed: Section.allClosed, browserOpen: false, simulators: opened) == [
                .agentScreen
            ])
        #expect(
            !SessionInspectorNewTab.menu(visible: available, open: [.agentScreen], canReopen: false).contains(
                .section(.agentScreen)))
    }

    @Test func newGatewayInspectorOffersSupportedTabsWithoutOpeningThem() {
        typealias Section = SessionInspector.Section
        let available = Section.gatewaySections(hasSession: true, files: true, terminal: true)
        let open = Section.open(
            visible: available, closed: Section.restoredClosedTabs(nil, gateway: true),
            browserOpen: false, simulators: [])
        #expect(open.isEmpty)
        #expect(
            Set(SessionInspectorNewTab.grid(visible: available, open: open, allowsConversation: false))
                == Set(available.map(SessionInspectorNewTab.section)))
    }

    @Test func subagentsAreOnlyOpenedOnDemandAndReuseTheirSessionTab() throws {
        let tabs = SessionMessageTabs()
        let sections = SessionInspector.Section.allCases
        #expect(
            !SessionInspectorNewTab.menu(visible: sections, open: [], canReopen: false)
                .contains { $0.title == "Subagents" })
        #expect(!SessionInspectorNewTab.grid(visible: sections, open: []).contains { $0.title == "Subagents" })
        tabs.open(.subagents(.init(workerID: "one")), in: "session")
        let first = try #require(tabs.workspace("session").tabs.first)
        tabs.open(.subagents(.init(workerID: "two")), in: "session")
        let current = try #require(tabs.workspace("session").tabs.first)
        #expect(first.id == current.id)
        #expect(current.content.isInspectorOnly)
        #expect(tabs.workspace("session").tabs.count == 1)
        #expect(tabs.workspace("session").selection == first.id)
        #expect(tabs.workspace("other-session").tabs.isEmpty)
        guard case .subagents(let request) = current.content else {
            Issue.record("Wrong tab content")
            return
        }
        #expect(request.workerID == "two")
        tabs.close(first.id, in: "session")
        #expect(tabs.workspace("session").tabs.isEmpty)
    }

    @Test func canvasIsFeaturedAndSourceControlRequiresShowMore() {
        let entries = SessionInspectorNewTab.grid(visible: SessionInspector.Section.allCases, open: [])
        #expect(
            SessionInspectorNewTab.collapsedGrid(entries) == [
                .section(.talk), .conversation, .section(.terminal), .section(.browser), .section(.files),
                .section(.design),
            ])
        #expect(entries.dropFirst(6).first == .section(.changes))
        #expect(SessionInspectorNewTab.section(.design).title == "Canvas")

        let limited = SessionInspectorNewTab.grid(visible: [.design, .changes], open: [], allowsConversation: false)
        #expect(SessionInspectorNewTab.collapsedGrid(limited) == [.section(.design)])
        #expect(limited.contains(.section(.changes)))
    }

    @Test func gatewayResetsOldAutomaticLayoutAndKeepsChosenTabs() {
        typealias Section = SessionInspector.Section
        let oldDefault = InspectorPresentation(selected: Section.files.rawValue, closed: "")
        #expect(Section.restoredClosedTabs(oldDefault, gateway: true) == Section.allClosed)
        #expect(Section.restoredClosedTabs(oldDefault, gateway: false).isEmpty)

        let chosenClosed = Section.allCases.filter { $0 != .terminal }.map(\.rawValue).joined(separator: "|")
        let chosen = InspectorPresentation(selected: Section.terminal.rawValue, closed: chosenClosed)
        let open = Section.open(
            visible: Section.gatewaySections(hasSession: true, files: true, terminal: true),
            closed: Section.restoredClosedTabs(chosen, gateway: true), browserOpen: false, simulators: [])
        #expect(open == [.terminal])

        let withExtra = InspectorPresentation(selected: Section.files.rawValue, closed: "", terminalTabs: [UUID()])
        #expect(Section.restoredClosedTabs(withExtra, gateway: true).isEmpty)
    }

    @Test func closingEverySectionLeavesNoForcedTab() throws {
        let sections = SessionInspector.Section.allCases
        let closed = sections.map(\.rawValue).joined(separator: "|")
        let presentation = InspectorPresentation(selected: "Browser", closed: closed)
        let restored = try JSONDecoder().decode(
            InspectorPresentation.self, from: JSONEncoder().encode(presentation))
        #expect(
            SessionInspector.Section.open(
                visible: sections, closed: restored.closed, browserOpen: false, simulators: []
            ).isEmpty)
    }

    @Test func reopeningOneSectionReturnsOnlyThatTab() {
        let sections = SessionInspector.Section.allCases
        for section in sections {
            let closed = sections.filter { $0 != section }.map(\.rawValue).joined(separator: "|")
            #expect(
                SessionInspector.Section.open(
                    visible: sections, closed: closed, browserOpen: section == .browser,
                    simulators: [section.rawValue]) == [section])
        }
    }

    @Test func browserAndSimulatorsFollowTheirOwnOpenState() {
        #expect(
            SessionInspector.Section.open(
                visible: [.browser, .iosSimulator, .androidEmulator], closed: "",
                browserOpen: false, simulators: []
            ).isEmpty)
        #expect(
            SessionInspector.Section.open(
                visible: [.timeline], closed: "Browser", browserOpen: true,
                simulators: ["iOS Simulator"]) == [.timeline])
    }

    @Test func unavailableLocalTabFallsBackToAnOpenTerminal() {
        typealias Section = SessionInspector.Section
        #expect(Section.changes.localFallback(in: [.terminal]) == .terminal)
        #expect(Section.changes.localFallback(in: [.terminal, .timeline]) == .timeline)
        #expect(Section.changes.localFallback(in: [.changes, .timeline]) == .changes)
        #expect(Section.changes.localFallback(in: []) == nil)
        #expect(Section.changes.gatewayFallback(in: [.terminal]) == nil)
    }

    @Test func newTabChoicesReuseTheCatalogAndHonorOpenTabs() {
        typealias Entry = SessionInspectorNewTab
        let all = SessionInspector.Section.allCases
        let grid = Entry.grid(visible: all, open: [])
        #expect(Set(grid) == Set(all.map(Entry.section) + [.conversation]))
        #expect(grid.count == all.count + 1)
        #expect(grid.allSatisfy { $0.cardDetail != nil })

        let visible: [SessionInspector.Section] = [.timeline, .terminal, .browser, .talk]
        let open: [SessionInspector.Section] = [.timeline, .terminal]
        #expect(Entry.grid(visible: visible, open: open) == [.section(.talk), .conversation, .section(.browser)])
        #expect(
            Entry.menu(visible: visible, open: open, canReopen: true)
                == [.reopenClosed, .conversation, .section(.terminal), .section(.browser), .section(.talk)])
    }

    @Test func renderEmptyPanel() async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_INSPECTOR_UI_DIR"] else { return }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = DockThemeStore.shared
        let previous = DockThemeRuntime.current
        let appearance = NSApplication.shared.appearance
        defer {
            DockThemeRuntime.current = previous
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = appearance
        }
        for theme: DockThemeID in [.clean, .island, .glass, .mono, .eInk] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = NSAppearance(
                named: [.clean, .eInk].contains(theme) ? .aqua : .darkAqua)
            for width in [300.0, 760.0] {
                let host = NSHostingView(
                    rootView: SessionInspectorEmptyView(
                        entries: [.section(.browser), .section(.terminal)], onOpen: { _ in }
                    ) { _ in
                        EmptyView()
                    }
                    .frame(width: width, height: 660).dockThemedRoot())
                host.frame = NSRect(x: 0, y: 0, width: width, height: 660)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(
                    to: root.appendingPathComponent("inspector-empty-\(theme.rawValue)-\(Int(width)).png"))
            }
        }
    }
}
