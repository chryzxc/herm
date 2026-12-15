import Foundation
import Testing

@testable import Herm

struct SessionSidebarSearchTests {
    private func session(_ id: String, title: String, preview: String = "", time: Double = 0) -> HermesSession {
        HermesSession(
            id: id, title: title, preview: preview, startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: time), messageCount: 1, source: "conversation")
    }

    @Test func gatewaySearchKeepsProfilesDistinctAndHidesExcludedProjectRows() {
        let rows = (0..<500).map { session("row-\($0)", title: "Chat \($0)").withPinned(false, profileID: "one") }
        let duplicate = rows[0].withPinned(false, profileID: "two")
        let tool = HermesSession(
            id: "tool-row", profileID: "one", title: "Internal", preview: "", startedAt: nil,
            messageCount: 1, source: "tool")
        let project = GatewayProject(
            summary: ProjectSummary(
                id: "project", name: "/work/example", repoCount: 1, sessionCount: rows.count,
                sessionIDs: Set(rows.map(\.id)), preview: nil, isActive: false), profileID: "one")
        let input = GatewaySessionSearch(
            gatewayID: "gateway", name: "Remote", profileID: nil, botChats: SessionSidebarBotChats(),
            sessions: [rows[0], duplicate], indexed: rows, projects: [project],
            hydrated: [project.id: .ready([tool, rows[1]])])
        #expect(input.matches("example").count == rows.count)
        #expect(input.matches("remote").count == rows.count + 1)
        #expect(input.matches("internal").isEmpty)
    }

    @Test func repeatedPreviewsKeepFormattingAndHandleChangingContent() {
        for _ in 0..<3 {
            #expect(SessionPreviewPresentation.summary("First   line\nnext") == "First line next")
            #expect(SessionPreviewPresentation.summary("Second [Herm rendering context v1] hidden") == "Second")
            #expect(SessionPreviewPresentation.summary(#"{"state":"in_progress"}"#) == "In Progress")
            #expect(SessionPreviewPresentation.summary("   ") == nil)
        }
    }

    @Test func searchesTitlesPreviewsAndProjectsIgnoringCaseAndSurroundingWhitespace() {
        let sessions = [
            session("title", title: "Deploy Herm"),
            session("preview", title: "Planning", preview: "Check DEPLOY logs"),
            session("project", title: "Release"),
            session("other", title: "Unrelated"),
        ]
        let matches = SessionSidebarSearch.sessions(
            matching: "  deploy\n", in: sessions, projects: ["project": "deploy-tools"])
        #expect(Set(matches.map(\.id)) == ["title", "preview", "project"])
        #expect(SessionSidebarSearch.sessions(matching: "missing", in: sessions, projects: [:]).isEmpty)
    }

    @Test func includesMatchesBeyondRecentLimitAndDeduplicatesPinsInNewestOrder() {
        let sessions = (0..<15).map { session("\($0)", title: "Chat \($0)", time: Double($0)) }
        let matches = SessionSidebarSearch.sessions(
            matching: "chat", in: sessions + [sessions[0]], projects: [:])
        #expect(matches.count == 15)
        #expect(matches.first?.id == "14")
        #expect(matches.last?.id == "0")
        #expect(SessionSidebarSearch.sessions(matching: " \n", in: sessions, projects: [:]).count == 15)
    }

    @Test func searchRequestExcludesBotMainChatsAndKeepsPinnedMatches() {
        let main = session("bot-main", title: "Build Herm", time: 3)
        let recent = session("recent", title: "Build Herm", time: 2)
        let pinned = session("pinned", title: "Release", time: 1)
        let request = SessionSidebarSearch.Request(
            query: "build", conversations: [main, recent], pinned: [recent, pinned],
            projects: [pinned.id: "build-tools"],
            scope: .init(mainChatIDs: [main.id], showsAllProfiles: true, selectedBotID: nil, visibleBots: []))
        #expect(request.matches().map(\.id) == [recent.id, pinned.id])
    }

    @Test func botChatExclusionUsesTheCanonicalTitleLineageAndProfileScopedRoster() throws {
        let bot = BotSummary(
            id: "kite", name: "Kite", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "shared", profileID: "kite"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let filter = SessionSidebarBotChats([bot])
        #expect(!filter.includes(session("shared", title: "Renamed"), fallbackProfileID: "kite"))
        #expect(filter.includes(session("shared", title: "Ordinary chat"), fallbackProfileID: "another"))
        #expect(
            SessionSidebarBotChats().includes(session("shared", title: "Other gateway"), fallbackProfileID: "kite"))
        #expect(!filter.includes(session("stored", title: "Bot Chat")))
        #expect(!filter.includes(session("Bot Chat", title: "Kite")))
        let compacted = try #require(
            DockModel.parseSession(
                [
                    "id": "compacted", "title": "Follow-up", "root_title": "Bot Chat",
                ], profileID: "kite"))
        #expect(!filter.includes(compacted.withPinned(true, profileID: "kite")))
        #expect(filter.includes(session("other", title: "Discuss Bot Chat improvements")))
    }

    @Test func previousResultsAreUnavailableAfterChangingQueryOrProfile() {
        let row = session("recent", title: "Build Herm")
        func request(_ query: String, profile: String) -> SessionSidebarSearch.Request {
            .init(
                query: query, conversations: [row], pinned: [], projects: [:],
                scope: .init(
                    mainChatIDs: [], showsAllProfiles: false, selectedBotID: nil, visibleBots: [],
                    profileScopeID: profile))
        }
        let original = request("build", profile: "first")
        let result = original.resolve()
        #expect(result.sessions(for: original) == [row])
        #expect(result.sessions(for: request("release", profile: "first")) == nil)
        #expect(result.sessions(for: request("build", profile: "second")) == nil)
    }
}
