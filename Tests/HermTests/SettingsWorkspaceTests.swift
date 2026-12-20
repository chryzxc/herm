import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class SettingsFixtureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var paths: [String] = []
    var fields: [String: [String: Any]] = [:]
    var config: [String: Any] = [:]
    var writes: [[String: Any]] = []
    var acknowledged = true
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        paths.append(path)
        return path.hasPrefix("/api/config/schema") ? ["fields": fields] : config
    }
    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] {
        paths.append("\(method) \(path)")
        writes.append(body)
        return ["ok": acknowledged]
    }
    func close() {}
}

@Suite("Settings workspace")
struct SettingsWorkspaceTests {
    @Test("configuration activation and categories share the schema")
    @MainActor
    func configLoadingReuse() async {
        let client = SettingsFixtureClient()
        var rpc = HermesControlRPC(client: client)
        var profile = "first"
        let editor = HermesConfigEditor(profile: { profile }, rpc: { rpc })
        await editor.load(forceSchema: false)
        await editor.loadIfNeeded()
        await editor.loadIfNeeded()
        let first = ["/api/config/schema?profile=first", "/api/config?profile=first"]
        #expect(client.paths == first)
        await editor.load(forceSchema: false)
        #expect(client.paths == first + ["/api/config?profile=first"])
        await editor.load()
        #expect(Array(client.paths.suffix(2)) == first)
        profile = "second"
        await editor.loadIfNeeded()
        let second = ["/api/config/schema?profile=second", "/api/config?profile=second"]
        #expect(Array(client.paths.suffix(2)) == second)
        let other = SettingsFixtureClient()
        rpc = HermesControlRPC(client: other)
        await editor.loadIfNeeded()
        #expect(other.paths == second)
    }

    @MainActor @Test func configSelectsDiscoveredOptionsAndPreservesExistingValues() async {
        let client = SettingsFixtureClient()
        client.fields = [
            "terminal.backend": ["type": "select", "options": ["local", "installed", "installed"]],
            "voice.voice_chat_mode": ["type": "select", "options": ["auto", "gemini-live"]],
            "stt.provider": ["type": "select", "options": ["local", "plugin"]],
            "tts.provider": ["type": "select", "options": ["edge", "deepinfra"]],
            "timezone": ["type": "select", "options": ["UTC"], "clearable": true],
        ]
        client.config = ["terminal": ["backend": "previous"]]
        let rpc = HermesControlRPC(client: client)
        let editor = HermesConfigEditor(rpc: { rpc })
        await editor.load()
        #expect(client.paths == ["/api/config/schema", "/api/config"])
        #expect(editor.options(for: "terminal.backend") == ["local", "installed", "previous"])
        #expect(editor.options(for: "voice.voice_chat_mode") == ["auto", "gemini-live"])
        #expect(editor.options(for: "stt.provider") == ["local", "plugin"])
        #expect(editor.options(for: "tts.provider") == ["edge", "deepinfra"])
        #expect(editor.options(for: "timezone") == ["", "UTC"])
    }

    @MainActor @Test func configExposesOnlySupportedVoiceFieldsForTheSelectedEngineAndProvider() async {
        let client = SettingsFixtureClient()
        client.fields = [
            "voice.greeting": ["type": "boolean"], "voice.grok_live.model": ["type": "string"],
            "voice.gemini_live.model": ["type": "string"], "stt.openai.model": ["type": "string"],
            "stt.openai.streaming_model": ["type": "string"], "stt.gemini.mode": ["type": "select"],
        ]
        client.config = ["voice": ["voice_chat_mode": "gemini-live"], "stt": ["enabled": true, "provider": "nous"]]
        let rpc = HermesControlRPC(client: client)
        let editor = HermesConfigEditor(rpc: { rpc })
        await editor.load()
        #expect(editor.isVisible("voice.greeting"))
        #expect(editor.isVisible("voice.gemini_live.model"))
        #expect(!editor.isVisible("voice.gemini_live.google_search"))
        #expect(!editor.isVisible("voice.grok_live.model"))
        #expect(editor.isVisible("stt.openai.model"))
        #expect(!editor.isVisible("stt.openai.streaming_model"))
        #expect(!editor.isVisible("stt.gemini.mode"))

        client.config = ["voice": ["voice_chat_mode": "chained"], "stt": ["enabled": true, "provider": "gemini"]]
        await editor.load()
        #expect(!editor.isVisible("voice.greeting"))
        #expect(!editor.isVisible("voice.gemini_live.model"))
        #expect(editor.isVisible("stt.gemini.mode"))
        client.config = ["stt": ["enabled": false]]
        await editor.load()
        #expect(editor.isVisible("stt.provider"))
        #expect(!editor.isVisible("stt.gemini.mode"))
    }

    @MainActor @Test func configWritesWaitForTheRightProfilesReceipt() async throws {
        let client = SettingsFixtureClient()
        client.config = ["voice": ["concise_responses": true]]
        let rpc = HermesControlRPC(client: client)
        var profile = "sample+one"
        let editor = HermesConfigEditor(profile: { profile }, rpc: { rpc })
        await editor.load()
        let key = "voice.concise_responses"
        @MainActor func save() async throws {
            editor.set(key, false)
            #expect(editor.value(key) as? Bool == true)
            for _ in 0..<100 where !editor.savingKeys.isEmpty {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(editor.savingKeys.isEmpty)
        }
        client.acknowledged = false
        try await save()
        #expect(editor.errors[key] != nil)
        #expect(editor.value(key) as? Bool == true)
        #expect(client.paths.last == "PUT /api/config?profile=sample%2Bone")
        let payload = client.writes.first as? [String: [String: [String: Bool]]]
        #expect(payload == ["config": ["voice": ["concise_responses": false]]])

        profile = "other"
        editor.set(key, false)
        await editor.loadIfNeeded()
        #expect(editor.errors[key] == nil)
        client.acknowledged = true
        try await save()
        #expect(client.writes.count == 2)
        #expect(client.paths.last == "PUT /api/config?profile=other")
        #expect(editor.value(key) as? Bool == false)
    }

    @MainActor @Test func desktopDiscoveryUsesOnlyAvailableFieldsAndWritesPathLists() async throws {
        let client = SettingsFixtureClient()
        let rpc = HermesControlRPC(client: client)
        let editor = HermesConfigEditor(rpc: { rpc })
        let key = "desktop.repo_scan_roots"
        await editor.load()
        #expect(!editor.isVisible(key))
        editor.set(key, ["/projects"])
        #expect(editor.savingKeys.isEmpty)
        client.config = ["desktop": ["repo_scan_enabled": true, "repo_scan_roots": [String]()]]
        await editor.load()
        #expect(editor.isVisible(key) && editor.type(of: key) == "list")
        #expect(!editor.isVisible("desktop.repo_scan_exclude_paths"))
        editor.set(key, ["/projects"])
        for _ in 0..<100 where !editor.savingKeys.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        let payload = client.writes.first as? [String: [String: [String: [String]]]]
        #expect(payload == ["config": ["desktop": ["repo_scan_roots": ["/projects"]]]])
        #expect(editor.value("desktop.repo_scan_enabled") as? Bool == true)
    }

    @MainActor @Test func integrationShortcutsFollowSettingsAndRespectPendingEdits() throws {
        let suite = "settings-shortcuts-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("selected", forKey: DockModel.selectedProfileKey)
        let client = SettingsFixtureClient()
        let gateway = GatewayConnectionSettings(id: "chosen", name: "Chosen", mode: .remote)
        let model = DockModel(
            defaults: defaults, loadArchives: false, rpcClient: client, secondaryGatewaySettings: gateway)
        defer { model.shutdown() }
        func store() -> WorkspaceStore {
            WorkspaceStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"))
        }
        let primary = IntegrationsWorkspaceState(client: SettingsFixtureClient(), store: store())
        let remote = IntegrationsWorkspaceState(client: client, store: store())
        remote.selectProfile("previous")
        let source = WorkspaceActivitySidebar.IntegrationGatewaySource(
            option: .init(id: gateway.id, name: gateway.name), workspace: { remote })
        var opened: [String?] = []
        @MainActor func manageServers() {
            WorkspaceActivitySidebar.routeIntegrationSettings(
                .mcp, model: model, current: primary, primary: primary, gateways: [source]
            ) { opened.append($0) }
        }
        primary.isDirty = true
        manageServers()
        #expect(primary.showsLeaveConfirmation && opened.isEmpty)
        primary.keepEditing()
        #expect(primary.isDirty && remote.profileID == "previous")
        manageServers()
        primary.discardAndLeave()
        #expect(opened == [gateway.id])
        #expect(remote.category == .mcp && remote.profileID == "selected")
        #expect(remote.workflow.service.profileID == "selected")
        #expect(primary.category == .skills && primary.profileID == nil)
        #expect(client.paths.isEmpty)

        // A return to the primary gateway must clear Integrations' separate selection.
        let main = DockModel(defaults: defaults, loadArchives: false, rpcClient: primary.workflow.client)
        defer { main.shutdown() }
        WorkspaceActivitySidebar.routeIntegrationSettings(
            .skills, model: main, current: remote, primary: primary, gateways: [source]
        ) { opened.append($0) }
        #expect(opened == [gateway.id, nil])
        #expect(primary.category == .skills && primary.profileID == "selected")
        #expect(remote.category == .mcp)
    }

    @Test("categories keep the documented order")
    func categoryOrder() {
        #expect(
            SettingsCategory.allCases == [
                .general, .gateway, .appearance, .statusBar, .notifications, .runtime, .subagents, .providers, .chat,
                .workspace,
                .safety, .browser, .passwords, .memory, .voice, .advanced, .integrations, .session, .diagnostics,
                .updates,
            ])
        let grouped = SettingsCategoryGroup.allCases.flatMap(\.categories)
        #expect(grouped.count == Set(grouped).count)
        #expect(Set(grouped) == Set(SettingsCategory.allCases))
        #expect(SettingsCategoryGroup.app.categories == [.general, .gateway, .appearance, .statusBar, .notifications])
        #expect(!SettingsCategoryGroup.agent.categories.map(\.rawValue).contains("bots"))
        #expect(SettingsCategory.general.title == "General")
        #expect(SettingsCategory.diagnostics.icon == .stethoscope)
    }

    @Test("persisted category falls back without rewriting unknown values")
    @MainActor
    func persistedCategoryFallback() throws {
        let suite = "SettingsCategory.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "herm.settings.category"
        let cases: [(String?, SettingsCategory)] = [
            (nil, .general), ("bots", .general), ("unknown", .general), ("providers", .providers),
        ]
        for (raw, expected) in cases {
            if let raw { defaults.set(raw, forKey: key) } else { defaults.removeObject(forKey: key) }
            let category = AppStorage(wrappedValue: SettingsCategory.general, key, store: defaults)
            #expect(category.wrappedValue == expected)
            #expect(defaults.string(forKey: key) == raw)
        }
    }

    @Test("layout switches at the native compact breakpoint")
    func layoutBreakpoint() {
        #expect(SettingsLayoutMode.forWidth(759) == .menu)
        #expect(SettingsLayoutMode.forWidth(760) == .rail)
        #expect(SettingsLayoutMode.forWidth(920) == .rail)
    }

    @Test("badges expose only actionable states")
    func badgeKinds() {
        #expect(
            SettingsCategoryBadge(kind: .dot, isWarning: true) != SettingsCategoryBadge(kind: .dot, isWarning: false))
        #expect(SettingsCategoryBadge(kind: .count(2), isWarning: true).kind == .count(2))
    }

    @Test("file limits live with the controls they configure")
    func configCategories() {
        let workspaceKeys = HermesConfigCatalog.pages[.workspace, default: []].flatMap(\.fields).map(\.key)
        #expect(workspaceKeys.contains("tool_output.max_bytes"))
        #expect(workspaceKeys.contains("tool_output.max_lines"))
        #expect(workspaceKeys.contains("tool_output.max_line_length"))
    }

    @Test("config editor writes nested partial updates over a unique catalog")
    @MainActor
    func configEditorPaths() {
        let root: [String: Any] = ["tts": ["provider": "openai", "openai": ["voice": "alloy"]]]
        let updated = HermesConfigEditor.setting(root, "tts.openai.model", "tts-1")
        #expect(HermesConfigEditor.nested(updated, "tts.openai.model") as? String == "tts-1")
        #expect(HermesConfigEditor.nested(updated, "tts.openai.voice") as? String == "alloy")
        #expect(HermesConfigEditor.nested(updated, "tts.provider") as? String == "openai")
        #expect(HermesConfigEditor.nested(["a": NSNull()], "a") == nil)

        let catalogKeys = HermesConfigCatalog.pages.values.flatMap { $0.flatMap(\.fields).map(\.key) }
        #expect(Set(catalogKeys).count == catalogKeys.count)
        #expect(!catalogKeys.contains("fallback_providers"))
    }
}
