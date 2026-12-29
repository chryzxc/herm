import Foundation
import Testing

@testable import Herm

struct ProviderQuotaTests {
    @Test func quotaContentComparisonIgnoresOnlyTheCheckTime() {
        let first = ProviderQuotaSnapshot(
            provider: "test", displayName: "Test", model: nil, updatedAt: Date(timeIntervalSince1970: 1),
            windows: [], safeDetail: nil)
        let second = ProviderQuotaSnapshot(
            provider: "test", displayName: "Test", model: nil, updatedAt: Date(timeIntervalSince1970: 2),
            windows: [], safeDetail: nil)
        let changed = ProviderQuotaSnapshot(
            provider: "test", displayName: "Test", model: nil, updatedAt: Date(timeIntervalSince1970: 2),
            windows: [], safeDetail: "Unavailable")
        #expect(first != second)
        #expect(first.hasSameContent(as: second))
        #expect(!first.hasSameContent(as: changed))
    }
    @Test func quotaWorkspaceNeedsAttentionFlagsCriticalOnly() {
        let critical = ProviderQuotaSnapshot(
            provider: "glm",
            displayName: "GLM",
            model: nil,
            updatedAt: .now,
            windows: [
                ProviderQuotaWindow(
                    id: "session", label: "Session", remainingPercent: 5, remainingDisplay: nil, limitDisplay: nil,
                    resetsAt: nil, resetsDisplay: nil)
            ],
            safeDetail: nil
        )
        let unknown = ProviderQuotaSnapshot(
            provider: "opencode",
            displayName: "OpenCode",
            model: nil,
            updatedAt: .now,
            windows: [],
            safeDetail: nil
        )

        #expect(QuotaWorkspacePresentation.needsAttention(critical))
        #expect(!QuotaWorkspacePresentation.needsAttention(unknown))
    }

    @Test func quotaWorkspaceOverviewSentenceHandlesCountsAndAvailableProviders() {
        #expect(
            QuotaWorkspacePresentation.overviewSentence(providerCount: 6, connectedCount: 3, attentionCount: 0)
                == "3 connected · 0 need attention · 3 available to connect")
        #expect(
            QuotaWorkspacePresentation.overviewSentence(providerCount: 2, connectedCount: 1, attentionCount: 1)
                == "1 connected · 1 needs attention · 1 available to connect")
        #expect(
            QuotaWorkspacePresentation.overviewSentence(
                providerCount: 2, connectedCount: 2, attentionCount: 1, showsAvailability: false)
                == "2 connected · 1 needs attention")
    }

    @MainActor
    @Test func parsesBoundedQuotaWindowsAndDropsInvalidValues() {
        let snapshot = ControlCenterModel.parseProviderQuota([
            "provider": "codex",
            "display_name": "Codex",
            "model": "gpt-5.3-codex",
            "updated_at": "2026-08-21T00:00:00Z",
            "windows": [
                ["id": "weekly", "label": "Weekly", "remaining_percent": 81.0, "resets_at": "2026-08-27T00:00:00Z"],
                ["id": "bad", "label": "Bad", "remaining_percent": 101],
                ["id": "weekly", "label": "Duplicate", "remaining_percent": 20],
            ],
        ])

        #expect(snapshot?.provider == "codex")
        #expect(snapshot?.windows.count == 1)
        #expect(snapshot?.windows.first?.threshold == .healthy)
        #expect(snapshot?.windows.first?.resetsAt != nil)
    }

    @MainActor
    @Test func malformedSnapshotIsUnavailableRatherThanFabricated() {
        #expect(ControlCenterModel.parseProviderQuota(["provider": "codex"]) == nil)
        #expect(
            ControlCenterModel.parseProviderQuota([
                "provider": "codex",
                "updated_at": "2026-08-21T00:00:00Z",
                "windows": [["id": "w", "label": "Weekly", "remaining_percent": -1]],
            ])?.windows.isEmpty == true)
    }

    @MainActor
    @Test func parsesFractionalResetTimestampsFromOpenCode() {
        let snapshot = ControlCenterModel.parseProviderQuota([
            "provider": "opencode",
            "display_name": "OpenCode Go",
            "updated_at": "2026-08-21T00:00:00.123Z",
            "uses_external_credentials": true,
            "windows": [
                [
                    "id": "rolling",
                    "label": "Session",
                    "remaining_percent": 82,
                    "resets_at": "2026-08-21T05:47:14.366Z",
                ]
            ],
        ])

        #expect(snapshot?.windows.first?.resetsAt != nil)
        #expect(snapshot?.usesExternalCredentials == true)
    }

    @Test func readsOpenCodeAccountsFromDataAndConfigDirectories() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let data = home.appendingPathComponent("custom-data")
        let config = home.appendingPathComponent(".config")
        for root in [data, config] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("opencode"), withIntermediateDirectories: true)
        }
        let dataFile = data.appendingPathComponent("opencode/auth.json")
        let configFile = config.appendingPathComponent("opencode/auth.json")
        try Data(#"{"opencode":{"key":"legacy fixture"}}"#.utf8).write(to: configFile)
        try Data(#"{"opencode-go":{"key":"go fixture"}}"#.utf8).write(to: dataFile)
        #expect(try OpenCodeQuotaService.loadExternalKey(home: home, dataHome: data.path) == "go fixture")
        try FileManager.default.removeItem(at: dataFile)
        #expect(try OpenCodeQuotaService.loadExternalKey(home: home, dataHome: data.path) == "legacy fixture")
        try FileManager.default.removeItem(at: configFile)
        #expect(try OpenCodeQuotaService.loadExternalKey(home: home, dataHome: data.path) == nil)
    }

    @Test func readsLegacyGLMFileCredentials() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let openCode = home.appendingPathComponent(".config/opencode/auth.json")
        let openUsage = home.appendingPathComponent(".config/openusage/zai.json")
        for file in [openCode, openUsage] {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let environment = ["HERMES_HOME": home.path]
        try Data(#"{"zhipu-coding-plan":{"apiKey":"OpenCode fixture"}}"#.utf8).write(to: openCode)
        try Data(#"{"key":"OpenUsage fixture"}"#.utf8).write(to: openUsage)
        #expect(try GLMQuotaService.loadExternalKey(home: home, environment: environment) == "OpenCode fixture")
        try FileManager.default.removeItem(at: openCode)
        #expect(try GLMQuotaService.loadExternalKey(home: home, environment: environment) == "OpenUsage fixture")
    }

    @Test func launchEnvironmentReadingsAreQuotaOnly() throws {
        let store = ProviderKeyStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let cases = [
            (DeepSeekQuotaService.keyLookup, "DEEPSEEK_API_KEY"),
            (OpenRouterQuotaService.keyLookup, "OPENROUTER_API_KEY"),
            (OpenCodeQuotaService.keyLookup, "OPENCODE_GO_API_KEY"),
            (OpenCodeQuotaService.keyLookup, "OPENCODE_API_KEY"),
            (OpenCodeQuotaService.keyLookup, "ZEN_API_KEY"),
            (GLMQuotaService.keyLookup, "ZHIPUAI_API_KEY"),
            (KimiQuotaService.keyLookup, "MOONSHOT_API_KEY"),
        ]
        for (lookup, name) in cases {
            let credential = try #require(
                try lookup.resolve(
                    store: store, environment: [name: " launch fixture "], readsHermesEnvironment: false))
            #expect(credential.key == "launch fixture")
            #expect(credential.markingSource(in: [:])["uses_external_credentials"] as? Bool == true)
        }
    }

    @Test func moonshotBalanceSkipsCodingKeysAtEverySource() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ProviderKeyStore(fileURL: home.appendingPathComponent("providers.json"))
        let codingPrefix = "sk-kimi-"
        try JSONSerialization.data(withJSONObject: ["kimi": ["key": codingPrefix]]).write(to: store.fileURL)
        let config = home.appendingPathComponent(".env")
        var environment = [
            "HERMES_HOME": home.path, "KIMI_API_KEY": codingPrefix, "KIMI_CODING_API_KEY": codingPrefix,
        ]
        func resolve() throws -> BalanceQuota.Credential? {
            try KimiQuotaService.keyLookup.resolve(store: store, environment: environment, readsHermesEnvironment: true)
        }
        try "KIMI_API_KEY=\(codingPrefix)\nKIMI_CODING_API_KEY=\(codingPrefix)".write(
            to: config, atomically: true, encoding: .utf8)
        #expect(try resolve() == nil)
        environment["MOONSHOT_API_KEY"] = "launch fixture"
        let external = try #require(try resolve())
        #expect(external.key == "launch fixture" && external.isExternal)
        try "KIMI_API_KEY=platform fixture".write(to: config, atomically: true, encoding: .utf8)
        let configured = try #require(try resolve())
        #expect(configured.key == "platform fixture" && !configured.isExternal)
        try JSONSerialization.data(withJSONObject: ["kimi": ["key": "saved fixture"]]).write(to: store.fileURL)
        #expect(try resolve()?.key == "saved fixture")
    }

    @MainActor
    @Test func normalizesGLMCreditLimitWindows() {
        let raw = GLMQuotaService.normalize(
            [
                "data": [
                    "level": "pro",
                    "limits": [
                        [
                            "type": "CREDIT_LIMIT", "unit": 3, "number": 5, "percentage": 21,
                            "nextResetTime": 1_786_073_946_574,
                        ],
                        [
                            "type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 37,
                            "nextResetTime": 1_786_660_486_998,
                        ],
                    ],
                ]
            ], now: Date(timeIntervalSince1970: 1_700_000_000))
        let snapshot = ControlCenterModel.parseProviderQuota(raw)
        #expect(snapshot?.provider == "glm")
        #expect(snapshot?.displayName == "GLM Coding Plan")
        #expect(snapshot?.windows.map(\.id) == ["session", "weekly"])
        #expect(snapshot?.windows.first?.remainingPercent == 79)
    }

    @MainActor
    @Test func normalizesDeepSeekBalance() {
        let raw = DeepSeekQuotaService.normalize(
            [
                "is_available": true,
                "balance_infos": [
                    [
                        "currency": "USD", "total_balance": "12.5", "granted_balance": "0.00",
                        "topped_up_balance": "12.5",
                    ]
                ],
            ], now: Date(timeIntervalSince1970: 1_700_000_000))
        let snapshot = ControlCenterModel.parseProviderQuota(raw)
        #expect(snapshot?.provider == "deepseek")
        #expect(snapshot?.windows.first?.remainingDisplay == "$12.50")
        #expect(snapshot?.windows.first?.remainingPercent == nil)
        #expect(snapshot?.windows.first?.amount == 12.5)
        #expect(snapshot?.windows.first?.limitDisplay == "Topped up")
        #expect(BalanceQuota.envValue("DEEPSEEK_API_KEY", in: "A=1\nexport DEEPSEEK_API_KEY=\"sk-x\"\n") == "sk-x")
        #expect(BalanceQuota.envValue("DEEPSEEK_API_KEY", in: "DEEPSEEK_API_KEY=\n") == nil)
    }

    @MainActor
    @Test func balanceCardsAddSpendTopModelAndRunwayFromHermesUsage() throws {
        let balance = try #require(
            ControlCenterModel.parseProviderQuota(
                DeepSeekQuotaService.normalize([
                    "is_available": true, "balance_infos": [["currency": "USD", "total_balance": "5.00"]],
                ])))
        func model(_ name: String, _ providers: [String], cost: Double, tokens: Int) -> TokenUsageReport.Model {
            .init(
                model: name, inputTokens: tokens, outputTokens: 0, estimatedCost: cost, sessions: 1, apiCalls: 2,
                tasks: [], providers: providers)
        }
        let usage = TokenUsageReport(
            days: 10, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, reasoningTokens: 0, estimatedCost: 0,
            actualCost: 0,
            sessions: 0, apiCalls: 0, daily: [],
            models: [
                model("deepseek-chat", ["deepseek"], cost: 0.5, tokens: 1000),
                model("deepseek-reasoner", [], cost: 0.5, tokens: 3000),
                model("deepseek-chat-or", ["openrouter"], cost: 9, tokens: 9),
            ],
            tasks: [], tools: [], skills: [], skillLoads: 0, distinctSkills: 0
        )
        let windows = ControlCenterModel.balanceUsageWindows(for: balance, usage: usage)
        #expect(windows.map(\.id) == ["hermes-spend", "hermes-top-model", "hermes-runway"])
        #expect(windows[1].remainingDisplay == "deepseek-reasoner")
        #expect(windows[2].remainingDisplay == "~50 days")
        #expect(ControlCenterModel.balanceUsageWindows(for: balance, usage: nil).isEmpty)
        let compact = EdgeQuotaPreview.compactWindows(balance.windows + windows)
        #expect(compact.map(\.label) == ["Balance", "Runway"])
        #expect(compact.map { EdgeQuotaPreview.ringValue($0.window) } == ["$5.00", "~50d"])
    }

    @MainActor
    @Test func normalizesKimiAndOpenRouterBalances() {
        let kimi = ControlCenterModel.parseProviderQuota(
            KimiQuotaService.normalize([
                "code": 0, "data": ["available_balance": 49.58, "voucher_balance": 46.58, "cash_balance": 3.0],
            ]))
        #expect(kimi?.windows.first?.remainingDisplay == "$49.58")
        #expect(kimi?.windows.first?.remainingPercent == nil)

        let openrouter = ControlCenterModel.parseProviderQuota(
            OpenRouterQuotaService.normalize(
                credits: ["data": ["total_credits": 20, "total_usage": 5]],
                key: ["data": ["limit": 10, "limit_remaining": 2.5, "usage": 7.5]]
            ))
        #expect(openrouter?.windows.map(\.id) == ["credits", "key-limit"])
        #expect(openrouter?.windows.map(\.remainingPercent) == [75, 25])

        let usageOnly = ControlCenterModel.parseProviderQuota(
            OpenRouterQuotaService.normalize(credits: nil, key: ["data": ["limit": NSNull(), "usage": 1.25]]))
        #expect(usageOnly?.windows.first?.remainingDisplay == "$1.25 spent")
    }

    @MainActor
    @Test func normalizesClaudeUsageWindows() {
        let raw = ClaudeQuotaService.normalize(
            [
                "five_hour": ["utilization": 25, "resets_at": "2026-08-22T12:00:00Z"],
                "seven_day": ["utilization": 40, "resets_at": "2026-08-27T12:00:00Z"],
                "seven_day_opus": ["utilization": 10],
            ], now: Date(timeIntervalSince1970: 1_700_000_000))
        let snapshot = ControlCenterModel.parseProviderQuota(raw)
        #expect(snapshot?.provider == "claude")
        #expect(snapshot?.windows.map(\.id) == ["five_hour", "seven_day", "seven_day_opus"])
        #expect(snapshot?.windows.first?.remainingPercent == 75)
    }

    @MainActor
    @Test func normalizesAntigravitySharedQuotaPools() {
        let raw: [String: Any] = [
            "response": [
                "groups": [
                    [
                        "buckets": [
                            ["bucketId": "gemini-5h", "remainingFraction": 0.82, "resetTime": "2026-08-22T12:00:00Z"],
                            ["bucketId": "gemini-weekly", "remainingFraction": 0.61],
                            ["bucketId": "3p-5h", "remainingFraction": 0.44],
                            ["bucketId": "3p-weekly", "remainingFraction": 0.33],
                            ["bucketId": "future-pool", "remainingFraction": 0.99],
                        ]
                    ]
                ]
            ]
        ]
        let snapshot = ControlCenterModel.parseProviderQuota(
            AntigravityQuotaService.normalize(raw, now: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(snapshot?.provider == "antigravity")
        #expect(snapshot?.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
        #expect(snapshot?.windows.first?.remainingPercent == 82)
    }

    private func snapshot(_ provider: String, _ windows: [(String, Double?, Date?)] = []) -> ProviderQuotaSnapshot {
        ProviderQuotaSnapshot(
            provider: provider,
            displayName: provider,
            model: nil,
            updatedAt: .now,
            windows: windows.map {
                ProviderQuotaWindow(
                    id: $0.0, label: $0.0, remainingPercent: $0.1, remainingDisplay: nil, limitDisplay: nil,
                    resetsAt: $0.2, resetsDisplay: nil)
            },
            safeDetail: nil
        )
    }

    @Test func quotaOrderPrefersSavedOrderThenCatalogGroupingAccounts() {
        let reported = ["codex", "codex-hermes-0", "codex-hermes-1", "claude", "glm"].map { snapshot($0) }
        let catalog = ["codex-hermes", "codex", "opencode", "glm", "claude"]

        let defaultOrder = QuotaWorkspacePresentation.ordered(reported, savedOrder: [], catalogOrder: catalog)
        #expect(defaultOrder.map(\.provider) == ["codex-hermes-0", "codex-hermes-1", "codex", "glm", "claude"])

        let custom = QuotaWorkspacePresentation.ordered(
            reported, savedOrder: ["claude", "codex-hermes-1", "gone"], catalogOrder: catalog)
        #expect(custom.map(\.provider) == ["claude", "codex-hermes-1", "codex-hermes-0", "codex", "glm"])
    }

    @Test func quotaMoveTakesTheTargetPosition() {
        let ids = ["a", "b", "c", "d"]
        #expect(QuotaWorkspacePresentation.moving("a", to: "c", in: ids) == ["b", "c", "a", "d"])
        #expect(QuotaWorkspacePresentation.moving("d", to: "b", in: ids) == ["a", "d", "b", "c"])
        #expect(QuotaWorkspacePresentation.moving("a", to: "a", in: ids) == ids)
        #expect(QuotaWorkspacePresentation.moving("x", to: "a", in: ids) == ids)
    }

    @Test func quotaOverviewUsesTheTightestWindowAndPrefersRecoveries() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let exhausted = snapshot(
            "codex", [("Session", 97, now.addingTimeInterval(120)), ("Weekly", 0, now.addingTimeInterval(21 * 3600))])
        let roomy = snapshot("claude", [("Session", 60, now.addingTimeInterval(600)), ("Weekly", 80, nil)])
        let unreported = snapshot("glm", [("Session", nil, nil)])

        #expect(QuotaWorkspacePresentation.effectiveRemaining(exhausted) == 0)
        #expect(QuotaWorkspacePresentation.bestAvailable([exhausted, roomy, unreported])?.provider == "claude")
        #expect(QuotaWorkspacePresentation.bestAvailable([unreported]) == nil)

        let recovery = QuotaWorkspacePresentation.nextReset([exhausted, roomy], now: now)
        #expect(recovery?.window.label == "Weekly")
        #expect(recovery?.restoresAttention == true)
        #expect(QuotaWorkspacePresentation.nextReset([roomy], now: now)?.restoresAttention == false)

        #expect(QuotaWorkspacePresentation.healthLabel(exhausted) == "Exhausted")
        #expect(QuotaWorkspacePresentation.healthLabel(roomy) == nil)
        #expect(QuotaWorkspacePresentation.healthLabel(snapshot("x", [("Weekly", 15, nil)])) == "Low")
    }

    @Test func compactQuotaUsesPageLimitingWindowAndSelectedProvider() {
        let codex = snapshot("codex-hermes-a", [("Session", 97, nil), ("Weekly", 0, nil)])
        let claude = snapshot("claude", [("Session", 60, nil)])
        let quotas = [claude, codex]
        let reading = QuotaWorkspacePresentation.reading(quotas, for: "openai-codex")
        #expect(reading?.snapshot == codex)
        #expect(reading?.window == QuotaWorkspacePresentation.limitingWindow(codex))
        #expect(reading?.remaining == 0)
        #expect(QuotaWorkspacePresentation.reading(quotas, for: "anthropic")?.snapshot == claude)
        #expect(QuotaWorkspacePresentation.reading(quotas, for: "glm") == nil)
        #expect(QuotaWorkspacePresentation.reading(quotas, for: nil)?.snapshot == codex)
        #expect(QuotaWorkspacePresentation.reading([], for: nil) == nil)
        let antigravity = snapshot(
            "antigravity",
            [("gemini-5h", 80, nil), ("gemini-weekly", 90, nil), ("3p-5h", 10, nil), ("3p-weekly", 0, nil)])
        #expect(EdgeQuotaPreview.compactWindows(antigravity.windows).map { $0.window } == antigravity.windows)
        #expect(QuotaWorkspacePresentation.reading([antigravity], for: "antigravity")?.remaining == 0)
    }

    @Test func composerQuotaPrefersReportedShortWindowAndFallsBackToOverall() {
        func label(_ windows: [(String, Double?, Date?)], provider: String = "openai-codex") -> String? {
            let quotas = [snapshot("codex", windows), snapshot("claude", [("Session", 1, nil)])]
            return QuotaWorkspacePresentation.reading(quotas, for: provider, preferShortWindow: true)?.window.label
        }
        #expect(label([("Overall", 1, nil), ("Weekly", 4, nil), ("Session", 80, nil)]) == "Session")
        #expect(label([("Overall", 1, nil), ("Weekly", 0, nil), ("Session", nil, nil)]) == "Weekly")
        #expect(label([("Overall", 0, nil), ("Session", nil, nil)]) == "Overall")
        #expect(label([("Overall", nil, nil)]) == nil)
        #expect(label([("Session", 50, nil)], provider: "glm") == nil)
    }

    @MainActor @Test func compactQuotaUsesHermesActivePooledAccount() {
        func account(_ id: String, _ remaining: Double?) -> ProviderQuotaSnapshot {
            var result = snapshot("codex-hermes-\(id)", [("Weekly", remaining, nil)])
            result.hermesCredential = HermesPooledCredential(
                provider: "openai-codex", id: id, label: id, position: 1)
            return result
        }
        let control = ControlCenterModel()
        control.providerQuotas = [account("exhausted", 0), account("active", 36)]
        control.hermesActiveCredentialKeys = ["openai-codex/active"]
        #expect(control.quotaReading(for: "openai-codex")?.remaining == 36)
        control.hermesActiveCredentialKeys = []
        #expect(control.quotaReading(for: "openai-codex") == nil)
        control.hermesActiveCredentialKeys = ["openai-codex/active"]
        control.providerQuotas = [account("exhausted", 0), account("active", nil)]
        #expect(control.quotaReading(for: "openai-codex") == nil)
    }

    @Test func quotaCompactDurationFormatsCountdowns() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(QuotaWorkspacePresentation.compactDuration(from: now, to: now.addingTimeInterval(30)) == "<1m")
        #expect(QuotaWorkspacePresentation.compactDuration(from: now, to: now.addingTimeInterval(45 * 60)) == "45m")
        #expect(
            QuotaWorkspacePresentation.compactDuration(from: now, to: now.addingTimeInterval(3 * 3600 + 20 * 60))
                == "3h 20m")
        #expect(QuotaWorkspacePresentation.compactDuration(from: now, to: now.addingTimeInterval(21 * 3600)) == "21h")
        #expect(QuotaWorkspacePresentation.compactDuration(from: now, to: now.addingTimeInterval(52 * 3600)) == "2d 4h")
    }

    @Test func providerNicknamesPersistTrimmedAndClearWhenBlank() throws {
        let suite = "ProviderQuotaTests.nicknames.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        ProviderNicknameStore(defaults: defaults).setNickname("  Work account ", for: "codex-hermes-1")
        #expect(ProviderNicknameStore(defaults: defaults).nickname(for: "codex-hermes-1") == "Work account")

        ProviderNicknameStore(defaults: defaults).setNickname("   ", for: "codex-hermes-1")
        #expect(ProviderNicknameStore(defaults: defaults).nickname(for: "codex-hermes-1") == nil)
    }

    @Test func hermesPoolIsTheSourceOfTruthForCodexAccounts() {
        let token = ["access_token": "a", "refresh_token": "r"]
        let store: [String: Any] = [
            // Hermes mirrors its device-code login into both places; the pool
            // copy must not produce a second card for the same account.
            "providers": ["openai-codex": ["tokens": token]],
            "credential_pool": [
                "openai-codex": [
                    ["id": "5796db", "label": "work", "priority": 1, "access_token": "b"],
                    ["id": "f4499e", "label": "device_code", "priority": 0, "access_token": "a"],
                    ["id": "broken", "label": "no token", "priority": 2],
                ]
            ],
        ]
        let credentials = CodexQuotaService.hermesCredentials(fromAuthStore: store)
        #expect(credentials.map { $0?.id } == ["f4499e", "5796db"])
        #expect(credentials.map { $0?.position } == [1, 2])
        #expect(credentials.first??.label == "device_code")
    }

    @Test func hermesPrimaryLoginIsUsedOnlyWithoutAPool() {
        let store: [String: Any] = ["providers": ["openai-codex": ["tokens": ["access_token": "a"]]]]
        let credentials = CodexQuotaService.hermesCredentials(fromAuthStore: store)
        #expect(credentials.count == 1)
        #expect(credentials.first! == nil)
    }

    @MainActor @Test func parsesHermesCredentialSoOnlyPooledAccountsAreRemovable() {
        var raw: [String: Any] = [
            "provider": "codex-hermes-f4499e",
            "display_name": "Codex (Account 1)",
            "updated_at": QuotaJSON.iso8601String(from: .now),
            "windows": [[String: Any]](),
            "safe_detail": "Hermes rejected this Codex sign-in.",
        ]
        #expect(ControlCenterModel.parseProviderQuota(raw)?.hermesCredential == nil)

        raw["hermes_credential"] =
            ["provider": "openai-codex", "id": "f4499e", "label": "device_code", "position": 1] as [String: Any]
        let snapshot = ControlCenterModel.parseProviderQuota(raw)
        #expect(
            snapshot?.hermesCredential
                == HermesPooledCredential(provider: "openai-codex", id: "f4499e", label: "device_code", position: 1))
        // A failed read still yields a card, so the account can be removed.
        #expect(snapshot?.windows.isEmpty == true)
    }

    @Test func parsesTheCredentialHermesSelectsFromAuthList() {
        let output = """
            openai-codex (2 credentials):
              #1  codex-2              oauth   id=5796db priority=0 device_code ←
              #2  device_code          oauth   id=f4499e priority=1 device_code

            openrouter (1 credentials):
              #1  key                  api_key id=5796db priority=0 env:OPENROUTER_API_KEY
            """
        #expect(ControlCenterModel.hermesActiveCredentialKeys(fromAuthList: output) == ["openai-codex/5796db"])
    }

    @Test func restoresPinnedHermesPrimaryOnlyUnderFillFirst() {
        let pool = [
            HermesPooledCredential(provider: "openai-codex", id: "ef9ee9", label: "codex-2", position: 1),
            HermesPooledCredential(provider: "openai-codex", id: "158a36", label: "device_code", position: 2),
        ]
        let slipped = ControlCenterModel.hermesPrimaryRestorePlan(pins: ["openai-codex": "158a36"], credentials: pool) {
            _ in "fill_first"
        }
        #expect(slipped.restore.map(\.id) == ["158a36"])
        let rotating = ControlCenterModel.hermesPrimaryRestorePlan(pins: ["openai-codex": "158a36"], credentials: pool)
        { _ in "round_robin" }
        #expect(rotating.restore.isEmpty)
        let inPlace = ControlCenterModel.hermesPrimaryRestorePlan(pins: ["openai-codex": "ef9ee9"], credentials: pool) {
            _ in nil
        }
        #expect(inPlace.restore.isEmpty && inPlace.forget.isEmpty)
        let removed = ControlCenterModel.hermesPrimaryRestorePlan(pins: ["openai-codex": "gone"], credentials: pool) {
            _ in "fill_first"
        }
        #expect(removed.forget == ["openai-codex"])
    }
}

struct QuotaPollScheduleTests {
    @Test func pageRefreshOnlyRunsAtTheSelectedIntervalWhileVisible() {
        for minutes in [0, -1, 2, Int.max] {
            #expect(QuotaPollSchedule.pageMinutes(minutes) == 0)
            #expect(QuotaPollSchedule.pageInterval(minutes: minutes, visible: true) == nil)
        }
        for minutes in [1, 5, 15] {
            #expect(QuotaPollSchedule.pageInterval(minutes: minutes, visible: false) == nil)
            #expect(QuotaPollSchedule.pageInterval(minutes: minutes, visible: true) == .seconds(minutes * 60))
        }
    }

    @Test func absentReadersRetryAndExplicitRefreshBypassesBackoff() {
        var schedule = QuotaPollSchedule()
        let scope = QuotaPollSchedule.Scope(binding: 1, client: nil, profile: "first", local: true)
        let request = QuotaPollSchedule.Request(scope: scope, readers: nil, scheduled: true)
        let generation = UUID()
        let started = schedule.begin(request, current: UUID(), generation: generation)
        #expect(started)
        let duplicate = schedule.begin(request, current: generation, generation: UUID())
        #expect(!duplicate)
        let now = ContinuousClock.now
        schedule.record("absent", absent: true, now: now)
        schedule.record("present", absent: false, now: now)
        #expect(schedule.deferredReaders(now: now + .seconds(30)) == ["absent"])
        #expect(schedule.deferredReaders(now: now + .seconds(60)).isEmpty)
        for _ in 0..<10 { schedule.record("absent", absent: true, now: now) }
        #expect(schedule.deferredReaders(now: now + .seconds(299)) == ["absent"])
        #expect(schedule.deferredReaders(now: now + .seconds(300)).isEmpty)
        let explicit = QuotaPollSchedule.Request(scope: scope, readers: nil, scheduled: false)
        let forced = schedule.begin(explicit, current: generation, generation: UUID())
        #expect(forced)
        #expect(schedule.deferredReaders(now: now).isEmpty)
        let other = QuotaPollSchedule.Scope(binding: 1, client: nil, profile: "second", local: true)
        let switched = schedule.begin(
            .init(scope: other, readers: nil, scheduled: true), current: UUID(), generation: UUID())
        #expect(switched)
        #expect(schedule.deferredReaders(now: now).isEmpty)
    }
}
