import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SettingsConstructionTests {
    @Test func allSettingsPagesFitTheMenuAndRailLayouts() throws {
        _ = NSApplication.shared
        let suite = "Herm.SettingsLayout.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, loadArchives: false, rpcClient: SettingsConstructionRPC())
        defer { model.shutdown() }
        let bots = BotModeModel(defaults: defaults, publishesGlobalMentions: false)
        let store = WorkspaceStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json"))
        let control = ControlCenterModel(capabilities: [])

        func scrollViews(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { scrollViews(in: $0) }
        }

        for category in SettingsCategory.allCases {
            defaults.set(category.rawValue, forKey: SettingsCategory.preferenceKey)
            let page = WorkspaceActivitySidebar(
                model: model, botMode: bots, store: store, control: control, workflow: DeveloperWorkflowModel(),
                showsHeader: false, showsModePicker: false, initialMode: .core,
                agentUpdateService: HermesUpdateService()
            )
            let host = NSHostingView(
                rootView: page.defaultAppStorage(defaults).dockThemedRoot().environment(\.dockHostVisible, false))
            host.sizingOptions = []
            for width in [CGFloat(480), 980] {
                host.frame = CGRect(x: 0, y: 0, width: width, height: 640)
                host.layoutSubtreeIfNeeded()
                let scrolls = scrollViews(in: host)
                let hasRail = SettingsLayoutMode.forWidth(width) == .rail
                #expect(scrolls.count == (hasRail ? 2 : 1), "\(category.title) at \(width)")
                let detail = try #require(scrolls.max { $0.frame.width < $1.frame.width })
                let viewport = detail.convert(detail.bounds, to: host)
                #expect(viewport.width > 0 && viewport.height > 0)
                #expect(viewport.maxX <= width + 1, "\(category.title) at \(width)")
                let document = try #require(detail.documentView)
                #expect(document.frame.width <= detail.contentSize.width + 1, "\(category.title) at \(width)")
            }
        }
    }

    @Test func stackedSettingsControlsChooseTheirCompactVariant() {
        func height(_ width: CGFloat) -> CGFloat {
            let row = SettingsPreferenceRow(title: "Options", detail: "") {
                ViewThatFits(in: .horizontal) {
                    Color.clear.frame(width: 340, height: 28)
                    Color.clear.frame(width: 120, height: 72)
                }
            }
            return NSHostingView(rootView: row.frame(width: width)).fittingSize.height
        }
        #expect(height(240) >= 72 + DockSpacing.group)
        #expect(height(640) == 52)
    }

    @Test func generalSettingsDoesNotLoadRuntimeCatalog() async throws {
        let model = DockModel(rpcClient: SettingsConstructionRPC())
        defer { model.shutdown() }
        let sidebar = WorkspaceActivitySidebar(
            model: model, botMode: BotModeModel(),
            store: WorkspaceStore(fileURL: URL(fileURLWithPath: "/tmp/herm-settings-construction-tests.json")),
            control: ControlCenterModel(capabilities: []), workflow: DeveloperWorkflowModel(),
            initialMode: .core, agentUpdateService: HermesUpdateService()
        )
        let host = NSHostingView(rootView: sidebar.settingsWorkspaceContent)
        host.frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.runtimeModelOptionsRefreshGeneration == 0)

        let runtimeHost = NSHostingView(rootView: sidebar.runtimeSettingsSection)
        runtimeHost.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        runtimeHost.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.runtimeModelOptionsRefreshGeneration == 1)
        withExtendedLifetime((host, runtimeHost)) {}
    }

    @Test func settingsDetailBuildsAndLaysOut() {
        let sidebar = WorkspaceActivitySidebar(
            model: DockModel(), botMode: BotModeModel(),
            store: WorkspaceStore(fileURL: URL(fileURLWithPath: "/tmp/herm-settings-construction-tests.json")),
            control: ControlCenterModel(capabilities: []), workflow: DeveloperWorkflowModel(),
            initialMode: .core, agentUpdateService: HermesUpdateService()
        )
        let host = NSHostingView(rootView: sidebar.settingsDetailScroll)
        host.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
    }
}

@MainActor
private final class SettingsConstructionRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
}
