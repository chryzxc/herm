import AppKit
import Testing

@testable import Herm

@MainActor
struct BotMentionsTests {
    @Test func activityChangesDoNotInvalidateMentionArtwork() {
        var bot = BotSummary(
            id: "fixture", name: "Fixture", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        BotMentions.update(bots: [bot], avatars: [:])
        defer { BotMentions.update(bots: [], avatars: [:]) }
        let revision = BotMentions.revision
        bot.liveBusy = true
        BotMentions.update(bots: [bot], avatars: [:])
        #expect(BotMentions.revision == revision)
        #expect(BotMentions.matches(in: "@fixture").first?.bot.liveBusy == true)
    }

    @Test func changingOneBotKeepsOtherPillsWarm() throws {
        _ = DockThemeStore.shared
        let first = BotSummary(
            id: "fixture-first", name: "Fixture First", title: nil, description: nil, model: nil, isActive: false,
            chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)
        var second = BotSummary(
            id: "fixture-second", name: "Fixture Second", title: nil, description: nil, model: nil, isActive: false,
            chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)
        BotMentions.update(bots: [first, second], avatars: [:])
        defer { BotMentions.update(bots: [], avatars: [:]) }
        let firstImage = try #require(BotMentions.pill(for: first, colorScheme: .dark))
        let secondImage = try #require(BotMentions.pill(for: second, colorScheme: .dark))
        let revision = BotMentions.revision

        second.faceAccessory = .scarf
        BotMentions.update(bots: [first, second], avatars: [:])
        let accessorized = try #require(BotMentions.pill(for: second, colorScheme: .dark))
        #expect(BotMentions.revision != revision)
        #expect(BotMentions.pill(for: first, colorScheme: .dark) === firstImage)
        #expect(accessorized !== secondImage)

        let upload = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }
        let avatar = try #require(upload.tiffRepresentation)
        BotMentions.update(bots: [first, second], avatars: [second.id: avatar])
        let uploaded = try #require(BotMentions.pill(for: second, colorScheme: .dark))
        #expect(uploaded !== accessorized)
        #expect(BotMentions.pill(for: first, colorScheme: .dark) === firstImage)
        BotMentions.update(bots: [first, second], avatars: [:])
        #expect(BotMentions.pill(for: second, colorScheme: .dark) === accessorized)
    }

    @Test func pillsKnownBotsAnywhereButLeavesCodeLinksAndStrangersAlone() {
        let rook = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        BotMentions.update(bots: [rook], avatars: [:])
        defer { BotMentions.update(bots: [], avatars: [:]) }

        let text = "Ask @Rook. Not me@rook, @nobody or `@rook`"
        #expect(BotMentions.matches(in: text).map { ($0.range.location, $0.bot.id) }.map(\.0) == [4, 36])

        let attributed = NSMutableAttributedString(
            string: "hi @rook and @rook", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        attributed.addAttribute(
            .font, value: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            range: NSRange(location: 13, length: 5))
        let pilled = BotMentions.pilled(attributed)
        #expect(pilled.string == "hi \u{FFFC} and @rook")
        let link = pilled.attribute(.link, at: 3, effectiveRange: nil) as? URL
        #expect(link.flatMap(BotMentions.previewBotID) == rook.id)
        #expect(pilled.attribute(.link, at: 10, effectiveRange: nil) == nil)
    }
    @Test func previewLinksRoundTripExactIdentitiesAndRejectMalformedLinks() {
        let id = "bot-name /?#&"
        #expect(BotMentions.previewBotID(BotMentions.previewURL(id)) == id)
        for value in [
            "https://bot?id=rook", "herm-bot-preview://other?id=rook", "herm-bot-preview://bot?id=",
            "herm-bot-preview://bot?id=rook&id=other",
        ] {
            #expect(BotMentions.previewBotID(URL(string: value)!) == nil)
        }
    }

}
