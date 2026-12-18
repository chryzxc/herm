import Testing

@testable import Herm

@MainActor
@Suite("Session source marks")
struct SessionSourceMarkTests {
    /// Every messaging platform key Hermes ships (core, bundled plugins, catalog plugins that left core).
    nonisolated private static let brandedSources = [
        "slack", "discord", "telegram", "whatsapp", "whatsapp_cloud", "signal", "bluebubbles", "google_chat",
        "teams", "mattermost", "matrix", "line", "ntfy", "simplex", "homeassistant", "qqbot", "weixin",
    ]

    @Test(arguments: brandedSources)
    func brandedSourcesLoadABundledMark(source: String) throws {
        let title = try #require(HermesSession.sourceTitle(source))
        let name = try #require(SessionSourcePill.brandMark(for: title), "\(source) → \(title) has no mark")
        #expect(ProviderMark.image(named: name) != nil, "missing ProviderIcons/\(name).svg")
    }

    @Test func platformKeysGetProperNames() {
        #expect(HermesSession.sourceTitle("irc") == "IRC")
        #expect(HermesSession.sourceTitle("qqbot") == "QQ")
        #expect(HermesSession.sourceTitle("homeassistant") == "Home Assistant")
        #expect(HermesSession.sourceTitle("wecom_callback") == "WeCom")
        #expect(HermesSession.sourceTitle("msgraph_webhook") == "Microsoft Graph")
        #expect(HermesSession.sourceTitle("cli") == nil)
    }

    @Test func unbrandedSourcesKeepALabeledPill() {
        for source in ["email", "sms", "webhook", "api_server", "cron", "dingtalk", "feishu", "wecom", "yuanbao"] {
            let title = HermesSession.sourceTitle(source) ?? ""
            #expect(SessionSourcePill.brandMark(for: title) == nil, "\(source)")
        }
    }
}
