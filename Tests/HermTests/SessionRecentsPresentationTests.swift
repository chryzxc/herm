import XCTest

@testable import Herm

final class SessionRecentsPresentationTests: XCTestCase {
    func testSectionDropsUseTheIndicatedEdgeIncludingBelowTheLastHeader() {
        let order: [SessionRailSection] = [.pinned, .recents, .agents, .projects, .automations, .unread]
        XCTAssertEqual(
            SessionRailSection.pinned.moved(in: order, relativeTo: .automations, after: true),
            [.recents, .agents, .projects, .automations, .pinned, .unread])
        XCTAssertEqual(
            SessionRailSection.projects.moved(in: order, relativeTo: .recents, after: false),
            [.pinned, .projects, .recents, .agents, .automations, .unread])
        XCTAssertEqual(SessionRailSection.agents.moved(in: order, relativeTo: .agents, after: true), order)
        XCTAssertEqual(SessionRailSection.unread.moved(in: order, relativeTo: .projects, after: false), order)
    }

    func testNewSectionsAppendToExistingOrder() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let statuses: [SessionRailSection] = [.unread, .needsYou, .running, .archived]
        XCTAssertEqual(
            SessionRailSection.stored(defaults), [.pinned, .recents, .agents, .projects, .automations] + statuses)
        XCTAssertEqual(
            SessionRailSection.stored(defaults).filter(\.isOverviewSection),
            [.pinned, .recents, .agents, .projects, .automations])
        defaults.set(["projects", "pinned", "recents"], forKey: SessionRailSection.storageKey)
        XCTAssertEqual(
            SessionRailSection.stored(defaults), [.projects, .pinned, .recents, .agents, .automations] + statuses)
        defaults.set(
            ["archived", "automations", "recents", "pinned", "projects"], forKey: SessionRailSection.storageKey)
        XCTAssertEqual(
            SessionRailSection.stored(defaults),
            [.archived, .automations, .recents, .pinned, .projects, .agents, .unread, .needsYou, .running])
    }

    func testMetadataPartitionsSessionsWithoutChangingOrder() {
        let sources = ["conversation", " CRON ", "cron_output", "automation", "unknown"]
        let sessions = sources.enumerated().map { index, source in
            HermesSession(id: "\(index)", title: "cron", preview: "", startedAt: nil, messageCount: 0, source: source)
        }
        let recents = SessionRecentsPresentation(sessions)
        XCTAssertEqual(recents.conversations.map(\.id), ["0", "4"])
        XCTAssertEqual(recents.automations.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(recents.conversations, SessionRecentsType.conversations.matching(sessions))
        XCTAssertEqual(recents.automations, SessionRecentsType.automation.matching(sessions))
        XCTAssertEqual(sessions[1].sourceBadgeTitle, "Cron")
        XCTAssertEqual(sessions[2].sourceBadgeTitle, "Cron output")
        XCTAssertEqual(sessions[3].sourceBadgeTitle, "Automation")
        // The native gateway stores Herm's own chats as `gui`.
        let herm = HermesSession(id: "gui", title: "", preview: "", startedAt: nil, messageCount: 0, source: "gui")
        XCTAssertNil(herm.sourceBadgeTitle)
    }
}
