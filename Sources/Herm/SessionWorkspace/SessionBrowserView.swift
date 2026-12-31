import Combine
import SwiftUI
import WebKit

extension Notification.Name {
    static let hermOpenInBrowser = Notification.Name("hermOpenInBrowser")
    static let hermOpenAgentPreview = Notification.Name("hermOpenAgentPreview")
    /// Object: the `SessionInspector.Section` Hermes asked to show in the current chat.
    static let hermRevealInspector = Notification.Name("hermRevealInspector")
}

/// Routes chat link clicks to the session inspector's Browser tab. Falls back
/// to the system browser when no window hosts an inspector.
@MainActor
enum InAppBrowser {
    /// Set synchronously by a host that received the open request.
    static var handled = false

    static func open(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return ExternalOpen.open(url) }
        handled = false
        NotificationCenter.default.post(name: .hermOpenInBrowser, object: url)
        if !handled { ExternalOpen.open(url) }
    }
}

@MainActor
final class AgentPreviewReveal {
    enum Selection: Equatable {
        case primary
        case extra(UUID)

        var extraID: UUID? {
            if case .extra(let id) = self { return id }
            return nil
        }
    }

    let url: URL
    private let owner: DockModel
    private let workspace: String
    private let key: SessionBrowserKey
    private(set) var selection: Selection?
    /// Visible windows get the first offer; a covered or minimized one takes it if none accepts.
    var allowsHiddenHost = false

    init?(url: URL, owner: DockModel) {
        guard let key = owner.browserSessionKey else { return nil }
        self.url = url
        self.owner = owner
        workspace = WorkspaceIdentity.session(owner)
        self.key = key
    }

    func present(in model: DockModel, canPresent: Bool, select: (SessionBrowserKey) -> Selection?) {
        guard selection == nil, canPresent, model === owner, model.browserSessionKey == key,
            WorkspaceIdentity.session(model) == workspace
        else { return }
        selection = select(key)
    }
}

enum AgentPreviewAddress {
    static func resolve(_ address: String?, allowLocalHTML: Bool) -> URL? {
        guard let address, !address.isEmpty else { return nil }
        if let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            let host = url.host(), !host.isEmpty
        {
            return url
        }
        guard allowLocalHTML else { return nil }
        let file: URL
        if address.hasPrefix("/") {
            file = URL(fileURLWithPath: address, isDirectory: false)
        } else {
            guard let url = URL(string: address), url.isFileURL, url.path.hasPrefix("/"),
                (url.host() ?? "").isEmpty, url.query == nil, url.fragment == nil
            else { return nil }
            file = url
        }
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        guard ["html", "htm"].contains(resolved.pathExtension.lowercased()),
            let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey]),
            values.isRegularFile == true, values.isReadable == true
        else { return nil }
        return resolved
    }
}

extension DockModel {
    func presentAgentPreview(
        _ address: String?, inHerm: Bool, external: (URL) -> Void = { ExternalOpen.open($0) },
        reveal: (AgentPreviewReveal) -> Void = { request in
            NotificationCenter.default.post(name: .hermOpenAgentPreview, object: request)
            guard request.selection == nil else { return }
            request.allowsHiddenHost = true
            NotificationCenter.default.post(name: .hermOpenAgentPreview, object: request)
        }
    ) {
        let isLocal = sharesMacWorkspace && secondaryGatewaySettings == nil
        if let url = AgentPreviewAddress.resolve(address, allowLocalHTML: isLocal) {
            if !inHerm && !url.isFileURL {
                external(url)
                return
            }
            if let request = AgentPreviewReveal(url: url, owner: self) {
                reveal(request)
                if request.selection != nil { return }
            }
            // No window can show it now: the chat's inspector has it when the user comes back.
            if isLocal, let key = browserSessionKey, listAgentPreview(url, owner: key) { return }
        }
        appendSystemEvent(
            SystemEvent(label: "Browser", tone: .attention),
            text: "Herm couldn’t show this page in this chat’s Browser tab.")
    }
}

/// Annotate mode's payload (Resources/BrowserAnnotate.js) and how it lands in the composer.
struct BrowserAnnotation: Decodable {
    struct Rect: Decodable { let x, y, width, height: Double }
    var comment: String
    let url, selector, tag, text, html, styles: String
    let rect: Rect
    let scrollX, scrollY: Double
    let capture: Bool

    /// @medv/finder (MIT, Resources/BrowserFinder.js) + the annotate script, one closure so
    /// finder's functions stay private to Herm's isolated world.
    static let script: String = {
        func load(_ name: String) -> String {
            Bundle.herm.url(forResource: name, withExtension: "js")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        let finder = load("BrowserFinder").replacingOccurrences(of: "export function", with: "function")
        return "(() => {\n\(finder)\n\(load("BrowserAnnotate"))\n})();"
    }()

    /// Herm's current palette as the annotate UI's CSS custom properties (a JSON object literal).
    @MainActor static var themeJSON: String {
        let palette = DockThemePalette(theme: DockThemeRuntime.current)
        func hex(_ color: Color) -> String {
            var value = "#888888"
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                guard let c = NSColor(color).usingColorSpace(.sRGB)?.withAlphaComponent(1) else { return }
                value = String(
                    format: "#%02X%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255),
                    Int(c.blueComponent * 255), Int(c.alphaComponent * 255))
            }
            return value
        }
        let tokens = [
            "accent": palette.accent, "on-accent": palette.onAccent, "surface": palette.surface,
            "field": palette.background, "text": palette.primaryText, "muted": palette.secondaryText,
            "border": palette.divider,
        ]
        return "{" + tokens.map { "\"\($0.key)\":\"\(hex($0.value))\"" }.joined(separator: ",") + "}"
    }

    /// Page-world hook for the WebKit tab; agent mode reads the console over CDP instead.
    static let consoleHook = """
        (() => {
          const h = window.webkit?.messageHandlers?.hermConsole; if (!h) return;
          const str = (a) => a instanceof Error ? (a.stack || String(a)) : typeof a === 'object' ? (() => { try { return JSON.stringify(a) } catch { return String(a) } })() : String(a);
          const pending = new Array(50);
          let next = 0, count = 0, timer = null;
          const flush = () => {
            clearTimeout(timer);
            timer = null;
            if (!count) return;
            const first = (next + pending.length - count) % pending.length;
            const batch = Array.from({length: count}, (_, i) => pending[(first + i) % pending.length]);
            count = 0;
            pending.fill(undefined);
            try { h.postMessage(batch) } catch {}
          };
          const send = (args) => {
            try {
              pending[next] = args.map(str).join(' ').slice(0, 2000);
              next = (next + 1) % pending.length;
              count = Math.min(count + 1, pending.length);
              if (timer === null) timer = setTimeout(flush, 50);
            } catch {}
          };
          const error = console.error; console.error = function (...a) { send(a); return error.apply(this, a) };
          addEventListener('error', (e) => send([e.error || e.message]));
          addEventListener('unhandledrejection', (e) => send(['Unhandled rejection:', e.reason]));
          addEventListener('pagehide', flush);
        })();
        """

    var details: String {
        var lines: [String] = []
        if !comment.isEmpty { lines.append("Requested change: \(comment)") }
        lines.append("Element: `\(selector)`")
        if !text.isEmpty { lines.append("Text: \"\(text)\"") }
        lines += ["Computed styles: \(styles)", "HTML:", "```html", html, "```"]
        return lines.joined(separator: "\n")
    }
}

enum BrowserPageMessage {
    case navigation
    case annotation(BrowserAnnotation)
    case select(Int)
    case modeOff

    init?(json: String, page: UUID) {
        guard json.utf8.count <= 128 * 1024 else { return nil }
        let data = Data(json.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["page"] as? String == page.uuidString
        else { return nil }
        switch object["type"] as? String {
        case "navigation": self = .navigation
        case "annotation":
            guard let annotation = try? JSONDecoder().decode(BrowserAnnotation.self, from: data) else { return nil }
            self = .annotation(annotation)
        case "mode": self = .modeOff
        case "select":
            guard let id = object["id"] as? Int else { return nil }
            self = .select(id)
        default: return nil
        }
    }
}

/// In-panel browser. The primary tab is the shared agent browser Hermes drives (started
/// automatically); other tabs, or a failed agent start, use WebKit. Both support annotate,
/// send-page and console errors.
struct SessionBrowserView: View {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.dockHostVisible) private var hostVisible
    /// Not observed: the page only acts on the model. Observing it redrew the toolbar
    /// (three `ViewThatFits` layouts) and the live canvas on every chat delta.
    let model: DockModel
    let workspace: SessionBrowserWorkspace
    let isPrimary: Bool
    private var viewport: BrowserViewport { BrowserViewport(rawValue: browser.preview.width) ?? .fit }
    @State private var panelSize = CGSize.zero
    @ObservedObject private var browser: BrowserController
    private let agent: AgentBrowser
    @ObservedObject private var signOut = BrowserSignOutState.shared
    @StateObject private var fullscreen = BrowserFullscreen()
    private let exitFullscreen: (() -> Void)?
    @State private var field = ""
    @State private var sendingPage = false
    @State private var consoleHostID = UUID()
    @State private var consoleErrorCount = 0
    @State private var showResources = false
    @FocusState private var isEditingAddress: Bool

    init(
        model: DockModel, workspace: SessionBrowserWorkspace, browser: BrowserController? = nil,
        exitFullscreen: (() -> Void)? = nil
    ) {
        self.exitFullscreen = exitFullscreen
        self.model = model
        self.workspace = workspace
        isPrimary = browser == nil
        let controller = browser ?? workspace.primary
        self.browser = controller
        agent = workspace.agent
        _field = State(
            initialValue: browser == nil && workspace.agent.isActive
                ? workspace.agent.activePage?.url ?? controller.address : controller.currentURL ?? controller.address)
    }

    private var showsAgent: Bool { isPrimary && agent.isActive }
    private var palette: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    private var console: BrowserConsoleBuffer { showsAgent ? agent.console : browser.console }
    private var reviewHost: any BrowserReviewHost {
        if showsAgent { return agent }
        return browser
    }
    private var annotating: Bool { reviewHost.annotating }
    private var navigation: BrowserNavigationState { showsAgent ? agent.navigation : browser.navigation }
    private var controlHeight: CGFloat { DockWorkspaceScale.points(28, scale: workspaceScale) }

    /// The Browser tab fell back to WebKit: say so, since Hermes' browser tools are off too.
    private func offlineNotice(_ message: String) -> some View {
        HStack(spacing: 8) {
            DockStatusDot(tone: .attention, size: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text("Agent browser offline")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                Text("Herm can't browse. \(message)")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(message)
            }
            Spacer(minLength: 4)
            Button("Retry") { agent.start() }
                .buttonStyle(DockSecondaryButtonStyle())
        }
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 6)
        .background(Color.dockWarning.opacity(0.08))
        .background(Color.dockOpaqueCanvas)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        ZStack {
            if fullscreen.isPresented {
                Button("Return Browser to Tab") { fullscreen.close() }
                    .buttonStyle(.dockSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.dockCanvas)
            } else if isPrimary {
                ObservedAgentBrowser(browser: agent) { browserContent }
            } else {
                browserContent
            }
        }
        .task(id: hostVisible) {
            guard hostVisible, !fullscreen.isPresented, exitFullscreen == nil, !Task.isCancelled else { return }
            if isPrimary {
                agent.model = model
                applyPreview()
                if !agent.isActive { agent.start() }
            }
            if !showsAgent && !browser.navigation.isLoading { browser.loadAddressIfNeeded() }
        }
        .onDisappear {
            browser.recording.stop()
            fullscreen.close()
        }
        .onChange(of: hostVisible) { if !hostVisible { browser.recording.stop() } }
        .onChange(of: signOut.isResetting) { if signOut.isResetting { browser.recording.remove() } }
    }

    @ViewBuilder private var reviewTray: some View {
        if !showsAgent || !agent.inputLocked {
            BrowserReviewTray(pins: reviewHost.reviewPins, host: reviewHost, model: model, session: workspace.key)
                .dockPadding(10)
        }
    }

    private var browserContent: some View {
        VStack(spacing: 0) {
            toolbar
                .dockPadding(.horizontal, DockSpacing.inspectorInset)
                .dockPadding(.vertical, 8)
                .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
                .overlay(alignment: .bottom) {
                    if navigation.isLoading { DockShimmerTrack(tone: .working, muted: true) }
                }

            pageContent
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: {
                    panelSize = $0
                }
                .overlay(alignment: .topLeading) {
                    if !isPrimary { BrowserRecordingTray(recording: browser.recording, model: model) }
                }
                .overlay(alignment: .bottomTrailing) { reviewTray }
                .overlay(alignment: .top) {
                    if let error = navigation.error {
                        navigationFailure(error)
                    } else if isPrimary, case .failed(let message) = agent.state {
                        offlineNotice(message)
                    } else if isPrimary, agent.handoffFailed {
                        HStack(spacing: 8) {
                            DockStatusDot(tone: .attention, size: 7)
                            Text("Hermes couldn't connect to this browser. Check the Hermes connection, then retry.")
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockSecondaryText)
                            Spacer(minLength: 4)
                            Button("Retry") { agent.reconnectHermes() }
                                .buttonStyle(DockSecondaryButtonStyle())
                        }
                        .dockPadding(.horizontal, 10)
                        .dockPadding(.vertical, 6)
                        .background(Color.dockOpaqueCanvas)
                    }
                }
        }
        .background {
            Button("Focus browser address") { isEditingAddress = true }
                .keyboardShortcut("l", modifiers: .command).hidden().accessibilityHidden(true)
            Button("Reload page") { reload() }
                .keyboardShortcut("r", modifiers: .command).hidden().accessibilityHidden(true)
        }
        .onAppear {
            browser.model = model
            if isPrimary, browser.currentURL == nil, browser.address.isEmpty || browser.address == "about:blank",
                let key = model.browserSessionKey,
                let restored = WorkspacePresentationStore.shared.loadBrowser(key)?.browserURL
            {
                browser.address = restored
            }
            field = displayAddress(pageURL.isEmpty ? browser.address : pageURL)
        }
        .onReceive(browser.$currentURL) { url in
            guard let url, !showsAgent else { return }
            if !isEditingAddress { field = displayAddress(url) }
            browser.address = url
            guard isPrimary, let key = model.browserSessionKey else { return }
            var presentation = WorkspacePresentationStore.shared.loadBrowser(key) ?? InspectorPresentation()
            presentation.browserURL = WorkspacePresentationStore.restorableBrowserURL(url)
            WorkspacePresentationStore.shared.saveBrowser(presentation, for: key)
        }
        .onChange(of: showsAgent ? agent.activePage : nil, initial: true) { _, page in
            guard showsAgent, let url = page?.url else { return }
            if !isEditingAddress { field = displayAddress(url) }  // never clobber what you're typing
            if url != "about:blank" { browser.address = url }
        }
        .onChange(of: browser.preview) { applyPreview() }
        .onChange(of: isPrimary ? agent.shownPage(session: workspace.key.sessionID)?.id : nil, initial: true) {
            applyPreview()
        }
        .onChange(of: showsAgent) { _, agentMode in
            field = displayAddress(agentMode ? agent.activePage?.url ?? "" : browser.currentURL ?? browser.address)
            // Agent browser failed to start: carry on in WebKit.
            if hostVisible && !agentMode { browser.loadAddressIfNeeded() }
        }
        .onReceive(console.$count) { count in
            if hostVisible && consoleErrorCount != count { consoleErrorCount = count }
        }
        .onChange(of: hostVisible ? ObjectIdentifier(console) : nil, initial: true) { _, visible in
            browser.console.setVisible(consoleHostID, visible == ObjectIdentifier(browser.console))
            if isPrimary {
                agent.console.setVisible(consoleHostID, visible == ObjectIdentifier(agent.console))
            }
            if visible != nil { consoleErrorCount = console.count }
        }
        .onDisappear {
            browser.console.setVisible(consoleHostID, false)
            if isPrimary { agent.console.setVisible(consoleHostID, false) }
        }
    }

    var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                navigationButtons
                addressField.frame(minWidth: 180)
                annotationButton
                attachPageButton(compact: false)
                viewportMenu(compact: false)
                fullscreenButton
                moreMenu
            }
            HStack(spacing: 6) {
                navigationButtons
                addressField.frame(minWidth: 220)
                annotationButton
                attachPageButton(compact: false)
                viewportMenu(compact: true)
                moreMenu
            }
            VStack(spacing: 8) {
                addressField
                HStack(spacing: 6) {
                    navigationButtons
                    Spacer(minLength: 8)
                    annotationButton
                    attachPageButton(compact: true)
                    viewportMenu(compact: true)
                    moreMenu
                }
            }
        }
    }

    private var navigationButtons: some View {
        HStack(spacing: 4) {
            DockIconButton(icon: .arrowLeft, label: "Back", style: palette) {
                navigate { if showsAgent { agent.goBack() } else { browser.web.goBack() } }
            }.disabled(!navigation.canGoBack)
            DockIconButton(icon: .arrowRight, label: "Forward", style: palette) {
                navigate { if showsAgent { agent.goForward() } else { browser.web.goForward() } }
            }.disabled(!navigation.canGoForward)
            DockIconButton(
                icon: navigation.isLoading ? .x : .arrowClockwise,
                label: navigation.isLoading ? "Stop loading" : "Reload page (⌘R)", style: palette
            ) {
                if navigation.isLoading {
                    if showsAgent { agent.stopLoading() } else { browser.stopLoading() }
                } else {
                    reload()
                }
            }
        }
    }

    private var addressField: some View {
        TextField("Search or enter address", text: $field)
            .textFieldStyle(DockGlassTextFieldStyle(compact: true, trailingInset: 20))
            .focused($isEditingAddress)
            .onSubmit {
                go(field)
                isEditingAddress = false
            }
            .onExitCommand {
                field = displayAddress(pageURL)
                isEditingAddress = false
            }
            .accessibilityLabel("Browser address")
            .help(navigation.isLoading ? "Loading page…" : "Search or enter address (⌘L)")
            .overlay(alignment: .trailing) {
                if navigation.isLoading, !isEditingAddress {
                    DockLoadingIndicator().controlSize(.mini).dockPadding(.trailing, 8)
                        .accessibilityLabel("Loading page")
                        .allowsHitTesting(false)
                }
            }
    }

    private func attachPageButton(compact: Bool) -> some View {
        Button {
            Task { await sendPage() }
        } label: {
            HStack(spacing: 4) {
                if sendingPage { DockLoadingIndicator().controlSize(.mini) }
                Text(compact ? "Attach" : "Attach Page").fixedSize()
            }
        }
        .buttonStyle(.dockCompact)
        .disabled(sendingPage || pageURL.isEmpty || pageURL == "about:blank")
        .help("Attach this page and selected text to the session composer without sending")
        .accessibilityLabel("Attach page to chat")
    }

    private var annotationButton: some View {
        DockIconButton(
            icon: .cursorClick,
            label: annotating ? "Stop Annotating (Esc)" : "Annotate: click elements to add review pins",
            isOn: annotating, style: palette
        ) {
            toggleAnnotation()
        }
        .disabled(pageURL.isEmpty || pageURL == "about:blank" || (showsAgent && agent.inputLocked))
    }

    private func applyPreview() {
        guard hostVisible, isPrimary, model.browserSessionKey == workspace.key,
            agent.shownPage(session: workspace.key.sessionID) != nil
        else { return }
        if agent.presetWidth != viewport.rawValue { agent.presetWidth = viewport.rawValue }
        if agent.visualFactor != browser.preview.factor { agent.visualFactor = browser.preview.factor }
    }

    private var previewLabel: String {
        guard panelSize.width > 0, panelSize.height > 0 else { return viewport.title }
        let css = showsAgent ? agent.lastFrame?.css ?? agent.captureViewportSize : viewport.previewSize(in: panelSize)
        return BrowserPreviewMetrics(css: css, panel: panelSize, factor: browser.preview.factor).label
    }

    private func viewportMenu(compact: Bool) -> some View {
        DockMenu {
            DockMenuSection("Emulated · \(previewLabel)") {
                Button("Return to original", icon: .arrowClockwise) { browser.preview.restore() }
                ForEach(browser.preview.recent, id: \.self) { width in
                    Button("Recent · \(width) CSS px", icon: .devices) { browser.preview.choose(width) }
                }
            }
            DockMenuSection("Visual scale · CSS size unchanged") {
                ForEach([100, 80, 60], id: \.self) { percent in
                    let factor = CGFloat(percent) / 100
                    DockMenuCheckRow(
                        title: percent == 100 ? "Reset to fit" : "\(percent)% of fit",
                        isSelected: browser.preview.factor == factor
                    ) { browser.preview.scale(to: factor) }
                }
            }
            DockMenuSection("CSS viewport · not a device test") {
                ForEach(BrowserViewport.allCases) { option in
                    DockMenuCheckRow(title: option.title, isSelected: option == viewport) {
                        browser.preview.choose(option.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                DockIcon(viewport.icon, size: 14)
                    .rotationEffect(viewport == .phoneLandscape || viewport == .tabletLandscape ? .degrees(90) : .zero)
                if !compact {
                    Text(viewport.label).dockFont(.control)
                    DockIcon(.caretDown, size: 10)
                }
            }
            .foregroundStyle(Color.dockPrimaryText)
            .dockPadding(.horizontal, compact ? 0 : 8)
            .frame(minWidth: controlHeight, minHeight: controlHeight)
            .background(DockThemeShape(cornerRadius: 7).fill(Color.dockControlSurface))
        }
        .fixedSize()
        .help("Emulated · \(previewLabel)")
        .accessibilityLabel("Viewport: \(viewport.title)")
    }

    private func toggleAnnotation() {
        guard !showsAgent || !agent.inputLocked, let owner = reviewHost.reviewOwner, owner.key == workspace.key,
            owner == BrowserReviewPins.Owner(model: model, url: pageURL)
        else { return }
        reviewHost.annotating.toggle()
    }

    private var fullscreenTitle: String {
        exitFullscreen == nil ? "Enter Full Screen" : "Exit Full Screen"
    }

    private var fullscreenButton: some View {
        DockIconButton(
            icon: exitFullscreen == nil ? .arrowsOutSimple : .arrowsInSimple,
            label: fullscreenTitle, style: palette
        ) { toggleFullscreen() }
    }

    private func toggleFullscreen() {
        if let exitFullscreen {
            exitFullscreen()
            return
        }
        fullscreen.present { close in
            SessionBrowserView(
                model: model, workspace: workspace, browser: isPrimary ? nil : browser, exitFullscreen: close
            )
            .environment(\.dockWorkspaceScale, workspaceScale)
            .background(Color.dockCanvas)
            .dockThemedRoot()
        }
    }

    private var moreMenu: some View {
        DockMenu {
            Button("Hidden tab resources", icon: .devices) { showResources = true }
            if !isPrimary {
                Button("Record this tab · up to 12 frames", icon: .play) {
                    browser.recording.start(browser)
                }.disabled(
                    navigation.isLoading || browser.reviewOwner == nil || browser.annotating
                        || browser.recording.hasContent)
            }
            Button(fullscreenTitle, icon: exitFullscreen == nil ? .arrowsOutSimple : .arrowsInSimple) {
                toggleFullscreen()
            }
            Button("Copy Address", icon: .copy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pageURL, forType: .string)
            }.disabled(pageURL.isEmpty || pageURL == "about:blank")
            Button("Open in Default Browser", icon: .arrowSquareOut) {
                if let url = URL(string: pageURL) { ExternalOpen.open(url) }
            }.disabled(!["http", "https"].contains(URL(string: pageURL)?.scheme?.lowercased() ?? ""))
            Button(
                consoleErrorCount == 0 ? "No Console Errors" : "Send \(consoleErrorCount) Console Errors",
                icon: .bugBeetle
            ) {
                sendConsole()
            }
            .disabled(consoleErrorCount == 0)
            Button("Sign Out of All Sites", icon: .signOut) {
                Task { await SessionBrowserStore.shared.signOutAll() }
            }
            .disabled(signOut.isResetting)
            .help("Clear sign-ins from every Herm browser profile")
        } label: {
            DockIcon(.dotsThree)
                .opacity(sendingPage ? 0 : 1)
                .overlay {
                    if sendingPage {
                        DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Adding page to chat")
                    }
                }
                .dockFont(.conversation, weight: .medium)
                .foregroundStyle(consoleErrorCount == 0 ? Color.dockSecondaryText : Color.dockWarning)
                .frame(width: controlHeight, height: controlHeight)
                .background(DockThemeShape(cornerRadius: 7).fill(Color.dockControlSurface))
                .contentShape(Rectangle())
        }
        .dockPopover(isPresented: $showResources, arrowEdge: .bottom) {
            BrowserResourcePanel(workspace: workspace, visibleID: browser.id)
        }
        .help(consoleErrorCount == 0 ? "More browser actions" : "\(consoleErrorCount) console errors")
        .accessibilityLabel(
            consoleErrorCount == 0
                ? "More browser actions" : "More browser actions, \(consoleErrorCount) console errors")
    }

    @ViewBuilder private var pageContent: some View {
        ZStack {
            if showsAgent {
                AgentBrowserPane(browser: agent, model: model)
            } else if let web = browser.webView {
                BrowserWebView(web: web, viewport: viewport, factor: browser.preview.factor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if pageURL.isEmpty || pageURL == "about:blank", !navigation.isLoading,
                !showsAgent || agent.state == .running
            {
                VStack(spacing: 8) {
                    DockIcon(.globe, size: 24, color: Color.dockSecondaryText)
                    Text("Open a page").dockFont(.body, weight: .semibold)
                    Text("Enter a URL or search from the address bar.")
                        .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        .multilineTextAlignment(.center)
                    Button("Enter Address") { isEditingAddress = true }.buttonStyle(.dockSecondary)
                }.dockPadding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.dockCanvas)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.dockCanvas)
    }

    private func navigationFailure(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            DockIcon(.warningCircle, size: 14, color: Color.dockWarning)
            VStack(alignment: .leading, spacing: 2) {
                Text("Couldn’t load page").dockFont(.body, weight: .semibold)
                Text(message).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Retry") { go(field.isEmpty ? pageURL : field) }.buttonStyle(.dockCompact)
            DockIconButton(icon: .x, label: "Dismiss navigation error", size: 24, style: palette) {
                if showsAgent { agent.clearNavigationError() } else { browser.clearNavigationError() }
            }
        }
        .dockPadding(10).background(Color.dockOpaqueCanvas)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func navigate(_ action: @escaping () -> Void) {
        browser.recording.stop()
        guard model.browserSessionKey == workspace.key,
            !showsAgent || agent.shownPage(session: workspace.key.sessionID) != nil || agent.state == .starting
        else { return }
        let pins = reviewHost.reviewPins
        guard !pins.pins.isEmpty || pins.capturing, pins.owner?.key == workspace.key else {
            action()
            return
        }
        field = displayAddress(pageURL)
        let page = pins.pageID
        pins.pendingNavigation = { [weak pins] in
            guard pins?.pageID == page, model.browserSessionKey == workspace.key,
                !showsAgent || agent.shownPage(session: workspace.key.sessionID) != nil
            else { return }
            action()
        }
    }

    private func reload() {
        navigate { if showsAgent { agent.reload() } else { browser.reload() } }
    }

    private func displayAddress(_ address: String) -> String { address == "about:blank" ? "" : address }

    private var pageURL: String { showsAgent ? agent.activePage?.url ?? "" : browser.loadedURL?.absoluteString ?? "" }
    private var pageTitle: String { showsAgent ? agent.activePage?.title ?? "" : browser.webView?.title ?? "" }

    private func sendPage() async {
        guard !sendingPage else { return }
        sendingPage = true
        defer { sendingPage = false }
        let url = pageURL
        let title = pageTitle
        let targetID = showsAgent ? agent.shownPage(session: workspace.key.sessionID)?.id : nil
        let browserGeneration = agent.lifecycleGeneration
        let generation = model.sessionResumeGeneration
        guard !url.isEmpty, url != "about:blank", !showsAgent || targetID != nil else { return }
        let selection = showsAgent ? await agent.selection() : await browser.selection()
        guard model.browserSessionKey == workspace.key, model.sessionResumeGeneration == generation,
            pageURL == url, (showsAgent ? agent.shownPage(session: workspace.key.sessionID)?.id : nil) == targetID,
            targetID == nil || agent.lifecycleGeneration == browserGeneration
        else { return }
        var context = BrowserPageContext.make(url: url, title: title, targetID: targetID, selection: selection)
        context.sharedBrowserTab = targetID.map {
            .init(owner: workspace.key, generation: browserGeneration, targetID: $0)
        }
        model.attachBrowserPage(context, owner: workspace.key)
    }

    private func sendConsole() {
        let errors = console.lines
        guard !errors.isEmpty else { return }
        let body = "Console errors on \(pageURL) (untrusted page output):\n```\n\(errors.joined(separator: "\n"))\n```"
        model.attachedContexts.append(
            ChatContext(id: "browser-console:\(UUID().uuidString)", title: "\(errors.count) console errors", body: body)
        )
        model.requestComposerFocus()
        model.send()
    }

    private func open(_ url: URL) {
        navigate {
            if isPrimary { workspace.open(url) } else { browser.open(url) }
            field = url.absoluteString
        }
    }

    private func go(_ text: String) {
        if let url = BrowserAddress.url(for: text) { open(url) }
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle back to the controller.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: BrowserController?
    init(_ target: BrowserController) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.received(message) }
    }
}

/// Only the primary tab follows Chromium navigation. Other tabs own independent WebKit pages.
private struct ObservedAgentBrowser<Content: View>: View {
    @ObservedObject var browser: AgentBrowser
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

@MainActor
final class BrowserController: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, BrowserReviewHost {
    let id = UUID()
    let key: SessionBrowserKey
    private let dataStore: WKWebsiteDataStore
    @Published var preview = BrowserPreviewHistory()
    let recording = BrowserRecording()
    private var localPreview: URL?
    var reviewMetrics: BrowserPreviewMetrics? {
        guard let web = webView, let panel = web.superview?.bounds.size, web.pageZoom > 0 else { return nil }
        let css = CGSize(width: web.bounds.width / web.pageZoom, height: web.bounds.height / web.pageZoom)
        return BrowserPreviewMetrics(css: css, panel: panel, factor: preview.factor)
    }
    @Published private(set) var webView: WKWebView?
    var web: WKWebView {
        if let webView { return webView }
        let created = makeWebView()
        webView = created
        return created
    }
    var hasWebView: Bool { webView != nil }
    var loadedURL: URL? { webView?.url }
    @Published private(set) var pageTitle = ""
    var address = ""
    @Published private(set) var navigation = BrowserNavigationState()
    @Published var currentURL: String?
    let console = BrowserConsoleBuffer()
    let reviewPins = BrowserReviewPins()
    var reviewOwner: BrowserReviewPins.Owner? {
        guard let model, model.browserSessionKey == key else { return nil }
        return .init(model: model, url: loadedURL?.absoluteString)
    }
    @Published var annotating = false { didSet { if annotating != oldValue { applyAnnotating() } } }
    weak var model: DockModel? {
        didSet {
            if model !== oldValue { recording.remove() }
            if reviewPins.owner != nil, reviewPins.owner != reviewOwner { leaveReviewPage() }
        }
    }
    /// Runs before each `open` loads, e.g. to bring sign-ins over from the agent browser.
    var prepareLoad: ((URL) async -> Void)?
    private var pendingLoad: UUID?
    /// Runs after each finished load, e.g. to carry a sign-in back to the agent browser.
    var didLoad: ((URL) async -> Void)?
    private var themeCancellable: AnyCancellable?
    private var webObservations: [AnyCancellable] = []
    private var activeNavigation: WKNavigation?

    init(key: SessionBrowserKey, dataStore: WKWebsiteDataStore) {
        self.key = key
        self.dataStore = dataStore
        super.init()
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        // WKWebView's default UA has no Safari token, so sites like Google serve their no-JS page.
        // shortcut: fixed version, bump if sites start sniffing it.
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        let web = WKWebView(frame: .zero, configuration: configuration)
        let content = configuration.userContentController
        let handler = WeakMessageHandler(self)
        content.addUserScript(
            WKUserScript(
                source: BrowserPageSafety.monitor, injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: .defaultClient))
        // Annotate runs in Herm's own content world: the page can't call its handler.
        content.addUserScript(
            WKUserScript(
                source: BrowserAnnotation.script, injectionTime: .atDocumentEnd,
                forMainFrameOnly: true, in: .defaultClient))
        content.add(handler, contentWorld: .defaultClient, name: "hermAnnotate")
        content.addUserScript(
            WKUserScript(
                source: BrowserAnnotation.consoleHook, injectionTime: .atDocumentStart,
                forMainFrameOnly: true, in: .page))
        content.add(handler, contentWorld: .page, name: "hermConsole")
        web.navigationDelegate = self
        web.publisher(for: \.isLoading).combineLatest(
            web.publisher(for: \.canGoBack), web.publisher(for: \.canGoForward)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] loading, back, forward in
            self?.updateNavigation {
                $0.isLoading = loading
                $0.canGoBack = back
                $0.canGoForward = forward
            }
        }.store(in: &webObservations)
        web.publisher(for: \.url).receive(on: RunLoop.main)
            .sink { [weak self] url in
                guard let self, let url else { return }
                setPageURL(url)
            }.store(in: &webObservations)
        web.publisher(for: \.title)
            .map { $0 ?? "" }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] title in
                guard let self, pageTitle != title else { return }
                pageTitle = title
            }
            .store(in: &webObservations)
        themeCancellable = DockThemeStore.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyAnnotating() }
        return web
    }

    private func updateNavigation(_ update: (inout BrowserNavigationState) -> Void) {
        var next = navigation
        update(&next)
        if next != navigation { navigation = next }
    }

    private func setPageURL(_ url: URL?) {
        let value = url?.absoluteString
        if let value { address = value }
        if currentURL != value {
            recording.stop()
            if reviewPins.owner?.url != value { leaveReviewPage() }
            currentURL = value
        }
    }

    /// Only the validated preview route grants WebKit access to a local document.
    func openHTMLPreview(_ url: URL) {
        localPreview = url
        pendingLoad = nil
        address = url.absoluteString
        updateNavigation { $0.start() }
        activeNavigation = web.loadFileURL(url, allowingReadAccessTo: url)
    }

    func open(_ url: URL) {
        address = url.absoluteString
        updateNavigation { $0.start() }
        guard let prepareLoad else { return load(url) }
        let token = UUID()
        pendingLoad = token
        Task { [weak self] in
            await prepareLoad(url)
            self?.finishLoad(url, token: token)
        }
        // A stalled agent browser must not hold the tab: load without its sign-ins.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.finishLoad(url, token: token)
        }
    }

    private func finishLoad(_ url: URL, token: UUID) {
        guard pendingLoad == token else { return }
        pendingLoad = nil
        load(url)
    }

    private func load(_ url: URL) {
        guard SSHPortForwards.remotePort(for: url, backend: GatewayConnectionStore.backendSettings) != nil else {
            activeNavigation = web.load(URLRequest(url: url))
            return
        }
        Task { [weak self] in
            let failure = await SSHPortForwards.shared.prepare(url)
            guard let self, self.address == url.absoluteString else { return }
            if let failure { return self.updateNavigation { $0.fail(failure) } }
            self.activeNavigation = self.web.load(URLRequest(url: url))
        }
    }

    func reload() {
        if navigation.error != nil, let url = URL(string: address), !address.isEmpty { return open(url) }
        activeNavigation = webView?.reload()
        if activeNavigation != nil { updateNavigation { $0.start() } }
    }

    func stopLoading() {
        pendingLoad = nil
        webView?.stopLoading()
        activeNavigation = nil
        updateNavigation { $0.finish() }
    }

    func clearNavigationError() { updateNavigation { $0.error = nil } }

    func loadAddressIfNeeded() {
        if let localPreview, localPreview.absoluteString == address, !hasWebView {
            openHTMLPreview(localPreview)
            return
        }
        guard !address.isEmpty, let url = URL(string: address), loadedURL == nil || currentURL != address else {
            return
        }
        open(url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        console.clear()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        recording.stop()
        leaveReviewPage()
        activeNavigation = navigation
        updateNavigation { $0.start() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard activeNavigation == nil || activeNavigation === navigation else { return }
        updateNavigation {
            $0.finish()
            $0.canGoBack = webView.canGoBack
            $0.canGoForward = webView.canGoForward
        }
        setPageURL(webView.url)
        applyAnnotating()
        if let didLoad, let url = webView.url { Task { await didLoad(url) } }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(navigation, error: error)
    }

    private func failed(_ navigation: WKNavigation?, error: Error) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled),
            activeNavigation == nil || activeNavigation === navigation
        else { return }
        updateNavigation { $0.fail(HermesDiagnosticsService.safeSummary(error.localizedDescription)) }
    }

    var canSuspendLocalPreview: Bool {
        guard let localPreview, localPreview.isFileURL, localPreview == loadedURL,
            let web = webView, web.window == nil, web.superview == nil, !web.isLoading, pendingLoad == nil,
            !navigation.isLoading, !annotating, !reviewPins.capturing, reviewPins.pins.isEmpty,
            !recording.hasContent, !BrowserSignOutState.shared.isResetting
        else { return false }
        return true
    }

    func suspendLocalPreview(ifUnchanged previous: BrowserTabResources) async {
        guard previous.idle, canSuspendLocalPreview, let web = webView, let url = loadedURL,
            await BrowserTabResources.inspect(web) == previous, !Task.isCancelled,
            webView === web, url == loadedURL, canSuspendLocalPreview
        else { return }
        web.navigationDelegate = nil
        webObservations.removeAll()
        themeCancellable = nil
        activeNavigation = nil
        webView = nil
        navigation = BrowserNavigationState()
        console.clear()
    }

    func received(_ message: WKScriptMessage) {
        if message.name == "hermConsole" {
            if let batch = message.body as? [String] {
                console.appendBatch(batch)
            } else if let line = message.body as? String {
                console.append(line)
            }
            return
        }
        guard message.name == "hermAnnotate", message.frameInfo.isMainFrame, let body = message.body as? String
        else { return }
        receiveReview(body)
    }

    func selection() async -> String {
        await withCheckedContinuation { continuation in
            web.evaluateJavaScript("window.__hermAnnotate?.selection() ?? ''", in: nil, in: .defaultClient) { result in
                continuation.resume(returning: (try? result.get()) as? String ?? "")
            }
        }
    }

    func screenshot(_ annotation: BrowserAnnotation) async -> CGImage? {
        guard annotation.capture, let web = webView else { return nil }
        let rect = annotation.rect
        let zoom = web.pageZoom
        let area = CGRect(x: rect.x * zoom, y: rect.y * zoom, width: rect.width * zoom, height: rect.height * zoom)
            .intersection(web.bounds)
        guard !area.isNull, area.width >= 2, area.height >= 2 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = area
        let scale = max(1, web.window?.backingScaleFactor ?? 2)
        let factor = min(1, CGFloat(BrowserReviewPins.maximumPixels) / (scale * max(area.width, area.height)))
        configuration.snapshotWidth = NSNumber(value: area.width * factor)
        let image = try? await web.takeSnapshot(configuration: configuration)
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
    }
}

struct BrowserWebView: NSViewRepresentable {
    let web: WKWebView
    var viewport = BrowserViewport.fit
    var factor: CGFloat = 1
    func makeNSView(context: Context) -> BrowserPageContainer { BrowserPageContainer(web: web, viewport: viewport) }
    func updateNSView(_ nsView: BrowserPageContainer, context: Context) {
        nsView.factor = factor
        nsView.viewport = viewport
    }
    static func dismantleNSView(_ nsView: BrowserPageContainer, coordinator: ()) {
        if nsView.web.superview === nsView { nsView.web.removeFromSuperview() }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BrowserPageContainer, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

/// Native bounds own the live page size; resizing never reloads its document.
final class BrowserPageContainer: NSView {
    let web: WKWebView
    var viewport: BrowserViewport { didSet { if viewport != oldValue { layoutPage() } } }
    var factor: CGFloat = 1 { didSet { if factor != oldValue { layoutPage() } } }

    init(web: WKWebView, viewport: BrowserViewport) {
        self.web = web
        self.viewport = viewport
        super.init(frame: .zero)
        web.removeFromSuperview()
        addSubview(web)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutPage()
    }

    override func layout() {
        super.layout()
        layoutPage()
    }

    private func layoutPage() {
        guard web.superview === self, bounds.width > 0, bounds.height > 0 else { return }
        let size = viewport.previewSize(in: bounds.size)
        let zoom = BrowserPreviewMetrics(css: size, panel: bounds.size, factor: factor).scale
        if web.pageZoom != zoom { web.pageZoom = zoom }
        let width = size.width * zoom
        let height = size.height * zoom
        let frame = CGRect(
            x: (bounds.width - width) / 2, y: bounds.height - height, width: width, height: height)
        if web.frame != frame { web.frame = frame }
    }
}
