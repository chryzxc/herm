import AppKit
import SwiftUI
import Testing
import WebKit

@testable import Herm

@MainActor
struct DesktopPluginHostTests {
    @Test func fullPageContentStartsAtTheTitleRowEdge() async throws {
        guard HermesDesktopPluginCatalog.supportedExports() != nil else { return }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = home.appendingPathComponent("desktop-plugins/layout-fixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try """
        import { ROUTES_AREA } from '@hermes/plugin-sdk'
        import { jsx } from 'react/jsx-runtime'
        export default {
          register(ctx) {
            ctx.register({ id: 'layout', area: ROUTES_AREA, data: { path: '/layout' },
              render: () => jsx('div', { children: 'Plugin layout fixture' }) })
          }
        }
        """.write(to: folder.appendingPathComponent("plugin.js"), atomically: true, encoding: .utf8)
        let store = DesktopPluginStore(home: home)
        await store.refresh()
        let plugin = try #require(store.pages.first)
        let host = DesktopPluginBridge.Host(
            client: PluginFixtureRPC(), events: HermesEventRouter(), openSession: { _, _ in false })
        let titleRow = DockTitleRow(height: DockWindowChrome.titleRowHeight, leadingClearance: 0)
        let hosting = NSHostingView(
            rootView: DesktopPluginPage(pluginID: plugin.id, store: store, host: host)
                .environment(\.dockTitleRow, titleRow))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        hosting.layoutSubtreeIfNeeded()

        func findWebView(_ view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { findWebView($0) }.first
        }
        for _ in 0..<30 where findWebView(hosting) == nil {
            try await Task.sleep(for: .milliseconds(20))
            hosting.layoutSubtreeIfNeeded()
        }
        let web = try #require(findWebView(hosting))
        let frame = hosting.convert(web.bounds, from: web)
        let top = hosting.isFlipped ? frame.minY : hosting.bounds.maxY - frame.maxY
        #expect(abs(top - titleRow.height) < 1)
    }

    @Test(arguments: [false, true])
    func rendersRequestedSurfaceWithTheDesktopSDK(asPane: Bool) async throws {
        // The SDK is a local build artifact and is not present in all CI jobs.
        guard let exports = HermesDesktopPluginCatalog.supportedExports() else { return }
        _ = NSApplication.shared
        let previous = DockThemeRuntime.current
        let revision = DockThemeRuntime.revision
        defer {
            DockThemeRuntime.current = previous
            DockThemeRuntime.revision = revision
        }
        DockThemeRuntime.current = .warmLight
        DockThemeRuntime.revision += 1
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent(asPane ? "plugin-fixture" : "hermes-osint-map")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = folder.appendingPathComponent("plugin.js")
        try """
        import { PANES_AREA, ROUTES_AREA, host, useTheme, useValue } from '@hermes/plugin-sdk'
        import { jsx } from 'react/jsx-runtime'

        function Fixture({ text }) {
          const { themeName, resolvedMode } = useTheme()
          const component = (role, className) => \(asPane) ? { 'data-herm-component': role } : { className }
          return jsx('div', { children: [
            jsx('style', { children: '.hom-btn--primary { height:34px; padding:0 14px; border-radius:8px } ' +
              '.hom-panel { padding:12px; border-radius:12px } .hom-tab { border-radius:6px }' }),
            jsx('span', { id: 'fixture', children: text }),
            jsx('input', { id: 'draft', 'data-skin': themeName, 'data-mode': resolvedMode,
              style: { color: 'var(--ui-text-primary)', backgroundColor: 'var(--ui-bg-editor)',
                borderColor: 'var(--ui-accent)' } }),
            jsx('button', { ...component('button', 'hom-btn hom-btn--primary'),
              'data-herm-variant': 'primary', id: 'action', type: 'button', children: 'Review',
              onClick: () => { document.getElementById('action').dataset.clicked = 'yes' } }),
            jsx('article', { ...(\(asPane) ? { 'data-slot': 'card', style: { padding: '12px' } }
              : { className: 'hom-panel' }), id: 'card' }),
            jsx('button', { className: 'hom-tab', id: 'tab', type: 'button', role: 'tab',
              'aria-selected': 'true', children: 'Events' }),
            jsx('button', { id: 'own-style', type: 'button', children: 'Custom',
              style: { minHeight: '19px', borderRadius: '7px' } }),
            jsx('textarea', { id: 'nested', style: { background: 'transparent' } }),
            jsx('select', { id: 'select', 'aria-label': 'View', style: { borderRadius: '19px' },
              children: [jsx('option', { value: 'map', children: 'Map' }),
                jsx('option', { value: 'list', children: 'List' })] }),
            jsx('input', { id: 'check', type: 'checkbox', 'aria-label': 'Show details' }),
            jsx('div', { id: 'popover', 'data-slot': 'popover-content', style: { borderRadius: '20px' } }),
            jsx('dialog', { id: 'dialog', style: { borderRadius: '18px' } }),
            jsx('span', { id: 'decoration', style: { borderRadius: '7px' } })
          ] })
        }
        function Memory() {
          return jsx(Fixture, { text: useValue(host.state.focusedStoredSessionId) + (useValue(host.state.awaitingResponse) ? ":working" : "") })
        }
        export default {
          register(ctx) {
            const style = getComputedStyle(document.documentElement)
            if (!['--ui-accent', '--ui-diff-add-background', '--ui-diff-remove-foreground', '--ui-surface-background']
                .every(key => style.getPropertyValue(key))) {
              throw new Error('Missing theme at registration')
            }
            ctx.register(\(asPane) ? { id: 'memory', area: PANES_AREA, render: Memory } : {
              id: 'page', area: ROUTES_AREA, data: { path: '/fixture' },
              render: () => jsx(Fixture, { text: 'page' })
            })
          }
        }
        """.write(to: entry, atomically: true, encoding: .utf8)

        let plugin = try #require(HermesDesktopPluginCatalog.scan(roots: [root], supported: exports).first)
        let host = DesktopPluginBridge.Host(
            client: PluginFixtureRPC(), events: HermesEventRouter(), openSession: { _, _ in false })
        let state = DesktopPluginPageState()
        let coordinator = DesktopPluginWebView.Coordinator(
            bridge: DesktopPluginBridge(pluginID: plugin.id, host: host), plugin: plugin, state: state,
            paneContext: asPane ? context(storedID: "first-chat") : nil)
        let web = coordinator.makeWebView()
        defer { coordinator.tearDown() }

        #expect(try await fixtureText(in: web, equals: asPane ? "first-chat" : "page", state: state))
        if asPane {
            var next = context(storedID: "second-chat")
            next.awaitingResponse = true
            coordinator.updatePaneContext(next)
            #expect(try await fixtureText(in: web, equals: "second-chat:working", state: state))
            next.connected = false
            coordinator.updatePaneContext(next)
            #expect(try await fixtureText(in: web, equals: "second-chat", state: state))
        }
        #expect(state.phase == .ready)
        let lightMetrics = try await componentMetrics(in: web)
        #expect(lightMetrics == expectedComponentMetrics())
        let before =
            try await web.evaluateJavaScript(
                """
                (() => {
                  const draft = document.querySelector('#draft')
                  window.fixtureDraft = draft
                  draft.value = 'Keep this draft'
                  draft.focus()
                  return [draft.dataset.skin, draft.dataset.mode, getComputedStyle(draft).backgroundColor,
                    getComputedStyle(draft).borderTopColor].join('|')
                })()
                """) as? String
        #expect(before?.hasPrefix("\(DockThemeID.warmLight.rawValue)|light|") == true)
        DockThemeRuntime.current = .pixel
        DockThemeRuntime.revision += 1
        var updated = false
        for _ in 0..<100 {
            coordinator.applyTheme(revision: DockThemeRuntime.revision, theme: .pixel)
            updated =
                (try await web.evaluateJavaScript(
                    """
                    (() => {
                      const draft = document.querySelector('#draft')
                      return draft === window.fixtureDraft && draft.value === 'Keep this draft' &&
                        document.activeElement === draft && draft.dataset.skin === '\(DockThemeID.pixel.rawValue)' &&
                        draft.dataset.mode === 'dark' && getComputedStyle(draft).colorScheme === 'dark'
                    })()
                    """) as? Bool) == true
            if updated { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(updated)
        let darkMetrics = try await componentMetrics(in: web)
        #expect(darkMetrics == expectedComponentMetrics())
        #expect(darkMetrics != lightMetrics)
        let retainsBehaviorAndSelection =
            try await web.evaluateJavaScript(
                """
                (() => {
                  const action = document.getElementById('action'), tab = document.getElementById('tab')
                  const card = document.getElementById('card')
                  const draft = getComputedStyle(document.getElementById('draft'))
                  const check = document.getElementById('check'), select = document.getElementById('select')
                  action.click()
                  check.click()
                  return action.dataset.clicked === 'yes' && tab.getAttribute('aria-selected') === 'true' &&
                    getComputedStyle(tab).backgroundColor === draft.borderTopColor &&
                    getComputedStyle(tab).color !== getComputedStyle(tab).backgroundColor &&
                    getComputedStyle(card).boxShadow !== 'none' && check.checked &&
                    getComputedStyle(check).accentColor !== 'auto' && select.options.length === 2
                })()
                """) as? Bool
        #expect(retainsBehaviorAndSelection == true)
        let after =
            try await web.evaluateJavaScript(
                """
                (() => {
                  const draft = document.querySelector('#draft')
                  return [draft.dataset.skin, draft.dataset.mode, getComputedStyle(draft).backgroundColor,
                    getComputedStyle(draft).borderTopColor].join('|')
                })()
                """) as? String
        #expect(before?.split(separator: "|").dropFirst(2) != after?.split(separator: "|").dropFirst(2))
    }

    private func componentMetrics(in web: WKWebView) async throws -> [Double]? {
        try await web.evaluateJavaScript(
            """
            (() => {
              const style = id => getComputedStyle(document.getElementById(id))
              const button = style('action'), card = style('card'), custom = style('own-style'), tab = style('tab')
              if (style('nested').backgroundColor !== 'rgba(0, 0, 0, 0)' || style('nested').boxShadow !== 'none') return []
              return [button.minHeight, button.paddingInlineStart, button.paddingBlockStart, button.borderTopLeftRadius,
                card.paddingTop, card.borderTopLeftRadius, tab.borderTopLeftRadius,
                custom.minHeight, custom.borderTopLeftRadius, style('decoration').borderTopLeftRadius,
                style('draft').borderTopLeftRadius, style('select').borderTopLeftRadius,
                style('popover').borderTopLeftRadius, style('dialog').borderTopLeftRadius].map(parseFloat)
            })()
            """) as? [Double]
    }

    private func expectedComponentMetrics() -> [Double] {
        let radius = DockThemeShape.action(theme: DockThemeRuntime.current).cornerRadius
        let size = DockButtonSize.compact
        return [
            size.height, size.horizontalPadding, size.verticalPadding, radius,
            DockSpacing.group, DockControlMetrics.paneRadius, max(0, radius - 1),
            19, 7, 7,
            radius, radius,
            radius, DockControlMetrics.paneRadius,
        ].map { Double($0) }
    }

    @Test func desktopSDKHandsOffToTheNativeComposer() async throws {
        guard let exports = HermesDesktopPluginCatalog.supportedExports() else { return }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("handoff-fixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        import * as SDK from '@hermes/plugin-sdk'
        import { jsx } from 'react/jsx-runtime'
        export default {
          async register(ctx) {
            const host = (sdk => sdk.host)(SDK)
            ctx.registerMany([
              { id: 'handoff', area: 'routes', data: { path: '/handoff' },
                render: () => jsx('div', { id: 'fixture', children: 'handoff ready' }) },
              { id: 'other', area: 'routes', data: { path: '/other' },
                render: () => jsx('div', { id: 'fixture', children: 'other page' }) }
            ])
            window.fixtureNavigate = () => host.navigate('/other?id=123')
            await host.openSession('linked-chat', { profile: 'work', intent: 'tab' })
            if (await host.composer.insertText('other-chat', 'Wrong chat')) throw new Error('Wrong chat accepted')
            if (!await host.composer.insertText('linked-chat', 'Review these notes', { mode: 'block' })) {
              throw new Error('Draft was not staged')
            }
            host.composer.focus('linked-chat')
            window.fixtureNewChat = async () => {
              const activation = { isActive: false }
              Object.defineProperty(navigator, 'userActivation', { value: activation, configurable: true })
              try {
                host.newChat()
                const background = host.composer.submit('new', 'Not a user request')
                activation.isActive = true
                host.newChat()
                const first = host.composer.submit('new', 'Brief me')
                const duplicate = host.composer.submit('new', 'Duplicate request')
                const stale = await host.composer.setDraft('new', 'Stale')
                host.newChat()
                const wrong = await host.composer.setDraft('linked-chat', 'Wrong chat')
                const staged = await host.composer.setDraft('new', 'Review this board')
                const repeated = host.composer.submit('new', 'Already staged')
                return [background, first, duplicate, stale, wrong, staged, repeated].join(',')
              } finally {
                delete navigator.userActivation
              }
            }
          }
        }
        """.write(to: folder.appendingPathComponent("plugin.js"), atomically: true, encoding: .utf8)

        let plugin = try #require(HermesDesktopPluginCatalog.scan(roots: [root], supported: exports).first)
        var calls: [DesktopPluginComposerAction] = []
        var drafts: [String] = []
        var opened = false
        let host = DesktopPluginBridge.Host(
            client: PluginFixtureRPC(), events: HermesEventRouter(),
            openSession: { id, profile in
                opened = id == "linked-chat" && profile == "work"
                return opened
            },
            composer: { id, action in
                guard opened, id == "linked-chat" else { return false }
                calls.append(action)
                return true
            },
            stageNewChatDraft: {
                drafts.append($0)
                return true
            })
        let state = DesktopPluginPageState()
        let coordinator = DesktopPluginWebView.Coordinator(
            bridge: DesktopPluginBridge(pluginID: plugin.id, host: host), plugin: plugin, state: state,
            paneContext: nil)
        let web = coordinator.makeWebView()
        defer { coordinator.tearDown() }
        #expect(try await fixtureText(in: web, equals: "handoff ready", state: state))
        #expect(plugin.canOpenPage)
        _ = try await web.evaluateJavaScript("window.fixtureNavigate()")
        #expect(try await fixtureText(in: web, equals: "other page", state: state))
        let accepted =
            try await web.callAsyncJavaScript(
                "return await window.fixtureNewChat()", arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(accepted == "false,true,false,false,false,true,false")
        for _ in 0..<100 {
            if (calls.count == 2 && !drafts.isEmpty) || state.phase == .failed { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(calls == [.insertBlock("Review these notes"), .focus])
        #expect(drafts == ["Brief me", "Review this board"])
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
