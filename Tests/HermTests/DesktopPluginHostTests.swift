import AppKit
import Testing
import WebKit

@testable import Herm

@MainActor
struct DesktopPluginHostTests {
    @Test(arguments: [false, true])
    func rendersRequestedSurfaceWithTheDesktopSDK(asPane: Bool) async throws {
        // The SDK is a local build artifact and is not present in all CI jobs.
        guard let exports = HermesDesktopPluginCatalog.supportedExports() else { return }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("plugin-fixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = folder.appendingPathComponent("plugin.js")
        try """
        import { PANES_AREA, ROUTES_AREA, host, useValue } from '@hermes/plugin-sdk'
        import { jsx } from 'react/jsx-runtime'

        function Memory() {
          return jsx('div', { id: 'fixture', children: useValue(host.state.focusedStoredSessionId) })
        }
        export default {
          register(ctx) {
            ctx.register({ id: 'memory', area: PANES_AREA, render: Memory })
            ctx.register({
              id: 'page', area: ROUTES_AREA, data: { path: '/fixture' },
              render: () => jsx('div', { id: 'fixture', children: 'page' })
            })
          }
        }
        """.write(to: entry, atomically: true, encoding: .utf8)

        let plugin = try #require(HermesDesktopPluginCatalog.scan(roots: [root], supported: exports).first)
        let host = DesktopPluginBridge.Host(client: PluginFixtureRPC(), events: HermesEventRouter()) { _ in false }
        let state = DesktopPluginPageState()
        let coordinator = DesktopPluginWebView.Coordinator(
            bridge: DesktopPluginBridge(pluginID: plugin.id, host: host), plugin: plugin, state: state,
            paneContext: asPane ? context(storedID: "first-chat") : nil)
        let web = coordinator.makeWebView()
        defer { coordinator.tearDown() }

        #expect(try await fixtureText(in: web, equals: asPane ? "first-chat" : "page", state: state))
        if asPane {
            coordinator.updatePaneContext(context(storedID: "second-chat"))
            #expect(try await fixtureText(in: web, equals: "second-chat", state: state))
        }
        #expect(state.phase == .ready)
    }

    private func context(storedID: String) -> DesktopPluginPaneContext {
        DesktopPluginPaneContext(
            storedSessionID: storedID, runtimeSessionID: "runtime", profile: "work", cwd: "", connected: true)
    }

    private func fixtureText(in web: WKWebView, equals expected: String, state: DesktopPluginPageState)
        async throws -> Bool
    {
        for _ in 0..<100 {
            if state.phase == .failed {
                Issue.record("Plugin host failed: \(state.failure ?? "Unknown error")")
                return false
            }
            if state.phase == .ready,
                (try? await web.evaluateJavaScript("document.querySelector('#fixture')?.textContent")) as? String
                    == expected
            {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}

@MainActor
private final class PluginFixtureRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func close() {}
}
