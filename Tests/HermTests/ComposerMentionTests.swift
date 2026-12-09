import Testing

@testable import Herm

struct ComposerMentionTests {
    @Test func annotatesEmbeddedAndMultipleMentionsWithCanonicalToolTargets() {
        let prompt = ComposerMentionPresentation.annotatedPrompt(
            "Ask @ZEPHYR and @rook to audit", profileIDs: ["zephyr", "rook"])
        #expect(prompt.hasPrefix("Ask @ZEPHYR and @rook to audit\n\n"))
        #expect(prompt.contains("message_agent target: \"zephyr\""))
        #expect(prompt.contains("message_agent target: \"rook\""))
        #expect(prompt.contains("If this session has no message_agent tool"))
        #expect(
            ComposerMentionPresentation.annotatedPrompt(
                "email@zephyr.com @unknown @file:path", profileIDs: ["zephyr", "file"])
                == "email@zephyr.com @unknown @file:path")
    }

    @Test func detectsUnfinishedMentionAtCursor() {
        #expect(ComposerMentionPresentation.activeToken(in: "Ask @cy") == "@cy")
        #expect(ComposerMentionPresentation.activeToken(in: "Ask @") == "@")
        #expect(ComposerMentionPresentation.activeToken(in: "Ask @cy ") == nil)
        #expect(ComposerMentionPresentation.activeToken(in: "email@example.com") == nil)
    }

    @Test func replacesUnfinishedMentionWithProfileIDAndTrailingSpace() {
        #expect(ComposerMentionPresentation.replacingActiveToken(in: "Ask @cy", with: "zephyr") == "Ask @zephyr ")
    }

    @Test func resolvesOneLeadingRosterMentionAsADirectBotRequest() {
        let request = ComposerMentionPresentation.directBotRequest(
            in: "@lumen audit the codebase for regressions",
            profileIDs: ["lumen", "zephyr"]
        )

        #expect(request?.profileID == "lumen")
        #expect(request?.text == "audit the codebase for regressions")
        #expect(
            ComposerMentionPresentation.directBotRequest(in: "Please @lumen audit this", profileIDs: ["lumen"]) == nil
        )
        #expect(
            ComposerMentionPresentation.directBotRequest(
                in: "@lumen audit this with @zephyr", profileIDs: ["lumen", "zephyr"]) == nil)
        #expect(ComposerMentionPresentation.directBotRequest(in: "@unknown audit this", profileIDs: ["lumen"]) == nil)
        #expect(ComposerMentionPresentation.directBotRequest(in: "@lumen", profileIDs: ["lumen"]) == nil)
    }

    @Test func relaysOneEmbeddedRosterMentionWithTheWholeMessage() {
        let ids = ["pilot", "zephyr"]
        let text = "i think 03 is done. @Pilot please work on 36"
        #expect(
            ComposerMentionPresentation.botRelayRequest(in: text, profileIDs: ids)
                == .init(profileID: "pilot", text: text))
        #expect(
            ComposerMentionPresentation.botRelayRequest(in: "@pilot audit this", profileIDs: ids)?.text == "audit this")
        #expect(
            ComposerMentionPresentation.botRelayRequest(in: "@pilot do it, then @pilot report", profileIDs: ids)?
                .profileID == "pilot")
        #expect(ComposerMentionPresentation.botRelayRequest(in: "ask @pilot and @zephyr", profileIDs: ids) == nil)
        #expect(ComposerMentionPresentation.botRelayRequest(in: "mail me@pilot.dev", profileIDs: ids) == nil)
        #expect(ComposerMentionPresentation.botRelayRequest(in: "@pilot", profileIDs: ids) == nil)
    }

    @Test func explainsWhenAPickedBotWouldNotBeReached() {
        func notice(_ draft: String, attachments: Bool = false, queued: Bool = false) -> String? {
            ComposerMentionPresentation.relayNotice(
                draft: draft, profileIDs: ["pilot", "zephyr"], hasAttachments: attachments,
                isQueued: queued)
        }
        #expect(notice("please @ne") == nil)
        #expect(notice("@pilot") == nil)
        #expect(notice("ask @pilot and @cy")?.hasPrefix("Select one Bot per message") == true)
        #expect(notice("ask @ne", attachments: true)?.hasPrefix("Bots get text only") == true)
        #expect(notice("ask @ne", queued: true)?.contains("wait behind queued prompts") == true)
    }

    @Test func attachmentsStayOnTheOrdinarySubmissionPathForBotMentions() {
        #expect(ComposerMentionPresentation.canDirectRouteBot(hasImages: false, hasPDF: false))
        #expect(!ComposerMentionPresentation.canDirectRouteBot(hasImages: true, hasPDF: false))
        #expect(!ComposerMentionPresentation.canDirectRouteBot(hasImages: false, hasPDF: true))
    }
}
