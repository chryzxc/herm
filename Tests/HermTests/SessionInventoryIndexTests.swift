import Testing

@testable import Herm

struct SessionInventoryIndexTests {
    @Test func profileResolutionKeepsDuplicateSessionIDsSeparate() {
        let rows = [row("shared", nil), row("other", "builder"), row("shared", "reviewer")]
        let inventory = SessionInventoryIndex(rows)
        var profiles: Set<String> = []
        inventory.addProfiles(for: "shared", rows: rows, fallback: "default", to: &profiles)
        #expect(profiles == ["default", "reviewer"])
        #expect(inventory.index(for: "shared") { rows[$0].profileID == "reviewer" } == 2)
        #expect(inventory.index(for: "shared") { rows[$0].profileID == "builder" } == nil)
        #expect(inventory.index(for: "missing") { _ in true } == nil)
    }

    private func row(_ id: String, _ profile: String?) -> HermesSession {
        HermesSession(
            id: id, profileID: profile, title: id, preview: "", startedAt: nil, messageCount: 0, source: "test")
    }
}
