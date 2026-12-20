import SwiftUI
import WebKit

struct AgentScreenPanel: View {
    let gateway: HermesGateway
    let profile: String
    let identity: UUID
    @State private var presented = false
    @State private var expanded = false
    @State private var blocker: String?
    @State private var installCommand: String?
    @State private var stream: URL?
    @State private var viewer = ""
    @State private var connected = false
    @State private var controlling = false
    @State private var busy = false
    @State private var status = "Connecting…"
    @State private var leaseRevision = 0
    @State private var key = ""

    var body: some View {
        ScreenPresentation(expanded: $expanded) {
            VStack(spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: profile).dockFont(.metadata, weight: .semibold).lineLimit(1).truncationMode(
                            .middle)
                        Text(status).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    }
                    Spacer()
                    if connected {
                        Button(controlling ? "Return control" : "Take control") { Task { await changeLease() } }
                            .disabled(busy)
                            .help(
                                controlling
                                    ? "Stop sending mouse and keyboard input and keep watching."
                                    : "Send mouse and keyboard input to the agent’s remote desktop.")
                    } else if !busy && gateway.isCurrentConnection(identity) && gateway.desktopBase != nil {
                        Button("Reconnect") { Task { await attach() } }
                            .help("Open a new view-only stream on this connection.")
                    }
                    Button {
                        expanded.toggle()
                    } label: {
                        DockIcon(expanded ? .arrowsInSimple : .arrowsOutSimple, size: 16).frame(width: 28, height: 28)
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityLabel(expanded ? "Exit full screen" : "Full screen")
                    .help(expanded ? "Return to the side panel (Esc)" : "Show Agent screen in full screen")
                }.buttonStyle(.dockCompact)
                if let stream, let base = gateway.desktopBase {
                    ScreenStream(url: stream, base: base, controlling: controlling) { active in
                        guard self.stream == stream else { return }
                        connected = active
                        status = active ? "Watching" : "Screen disconnected"
                        if !active { detach() }
                    }.id(stream)
                } else if let blocker {
                    Spacer()
                    Text(verbatim: blocker).textSelection(.enabled).frame(maxWidth: 600)
                    Spacer()
                } else if let installCommand {
                    Spacer()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Set up the remote desktop").dockFont(.body, weight: .semibold)
                        Text(
                            "Review this command and run it in the gateway server’s terminal, directly or over SSH. Then choose Reconnect."
                        )
                        Text(verbatim: installCommand).monospaced().textSelection(.enabled)
                        DockCopyButton(
                            installCommand, label: "Copy command", accessibilityLabel: "Copy server setup command"
                        )
                        .help("Copy the installation command without running it on this Mac or the server.")
                    }.frame(maxWidth: 600, alignment: .leading)
                    Spacer()
                } else {
                    Spacer()
                }
            }.dockFont(.body).foregroundStyle(Color.dockPrimaryText).tint(Color.dockAccent)
                .dockPadding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.dockCanvas)
        }
        .task {
            presented = true
            await attach()
        }
        .onReceive(gateway.screenEvents) { event in
            guard !key.isEmpty, event["profile_key"] as? String == key else { return }
            if event["running"] as? Bool == false {
                status = "Screen stopped"
                detach()
            } else if let lease = event["lease"] as? [String: Any] {
                leaseRevision += 1
                update(lease)
            }
        }
        .onReceive(gateway.screenDisconnected) { _ in
            status = "Gateway disconnected. Close this viewer and reopen it after reconnecting."
            detach()
        }
        .onDisappear {
            presented = false
            expanded = false
            detach()
        }
    }

    private func attach() async {
        guard !busy else { return }
        blocker = nil
        installCommand = nil
        guard gateway.isCurrentConnection(identity), gateway.desktopBase != nil else {
            status = "Close this viewer and reopen Agent screen on a secure connection."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let params = ["profile": profile]
            let state = try await gateway.request(HermesFeatureIDs.ID.displayStatus.rawValue, params: params)
            guard gateway.isCurrentConnection(identity), presented else { return }
            guard state["supported"] as? Bool == true else {
                status = "This server does not support a remote desktop."
                return
            }
            guard state["installed"] as? Bool == true else {
                status = "Remote desktop packages are missing."
                if state["placement"] as? String == "gateway", let command = state["install_command"] as? String,
                    !command.isEmpty
                {
                    installCommand = command
                }
                return
            }
            if state["running"] as? Bool != true {
                if let reason = state["blocker"] as? String, !reason.isEmpty {
                    blocker = reason
                    status = "Desktop cannot start"
                    return
                }
                _ = try await gateway.request(HermesFeatureIDs.ID.displayStart.rawValue, params: params)
            }
            guard gateway.isCurrentConnection(identity), presented else { return }
            let result = try await gateway.request(HermesFeatureIDs.ID.displayObserve.rawValue, params: params)
            guard let ticket = result["ticket"] as? String, let id = result["viewer_id"] as? String,
                let profileKey = result["profile_key"] as? String, gateway.isCurrentConnection(identity), presented
            else { throw CancellationError() }
            let url = try await gateway.displayURL(ticket: ticket)
            guard gateway.isCurrentConnection(identity), presented else { return }
            key = profileKey
            viewer = id
            stream = url
            status = "Opening stream…"
        } catch { status = "Could not open the remote display." }
    }

    private func update(_ lease: [String: Any]) {
        controlling = DisplayLink.owns(lease, viewer: viewer)
        status =
            controlling
            ? "You have control" : (lease["holder"] as? String == "human" ? "Another viewer has control" : "Watching")
    }

    private func changeLease() async {
        guard !busy, connected, gateway.isCurrentConnection(identity) else { return }
        busy = true
        defer { busy = false }
        let id = viewer
        let revision = leaseRevision
        let taking = !controlling
        do {
            let result = try await gateway.request(
                taking
                    ? HermesFeatureIDs.ID.displayLeaseAcquire.rawValue
                    : HermesFeatureIDs.ID.displayLeaseRelease.rawValue,
                params: ["profile": profile, "viewer_id": id])
            guard id == viewer, connected, presented else {
                if taking { release(id) }
                return
            }
            if revision == leaseRevision, let lease = result["lease"] as? [String: Any] { update(lease) }
        } catch { status = "Control change not confirmed" }
    }

    private func release(_ id: String) {
        Task {
            guard gateway.isCurrentConnection(identity) else { return }
            _ = try? await gateway.request(
                HermesFeatureIDs.ID.displayLeaseRelease.rawValue, params: ["profile": profile, "viewer_id": id])
        }
    }

    private func detach() {
        if !viewer.isEmpty, controlling || busy { release(viewer) }
        viewer = ""
        key = ""
        blocker = nil
        installCommand = nil
        stream = nil
        controlling = false
        connected = false
    }
}

/// Move the same hosted content, not a second viewer with a single-use ticket.
private struct ScreenPresentation<Content: View>: NSViewRepresentable {
    @Binding var expanded: Bool
    @ViewBuilder let content: () -> Content

    final class Container: NSView {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        var escape: Any?

        func collapse() {
            if let escape { NSEvent.removeMonitor(escape) }
            escape = nil
            if host.isInFullScreenMode { host.exitFullScreenMode(options: nil) }
            host.frame = bounds
        }
    }

    func makeNSView(context: Context) -> Container {
        let view = Container()
        view.host.sizingOptions = []
        view.host.autoresizingMask = [.width, .height]
        view.addSubview(view.host)
        return view
    }

    func updateNSView(_ view: Container, context: Context) {
        let host = view.host
        host.rootView = AnyView(content().environment(\.self, context.environment))
        guard expanded != host.isInFullScreenMode else { return }
        guard expanded else {
            view.collapse()
            return
        }
        let flag = $expanded
        guard let screen = view.window?.screen,
            host.enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false])
        else {
            DispatchQueue.main.async { flag.wrappedValue = false }
            return
        }
        view.escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak host] event in
            guard event.keyCode == 53, event.window === host?.window else { return event }
            flag.wrappedValue = false
            return nil
        }
    }

    static func dismantleNSView(_ view: Container, coordinator: ()) {
        view.collapse()
        view.host.rootView = AnyView(EmptyView())
    }
}

private struct ScreenStream: NSViewRepresentable {
    let url: URL
    let base: URL
    let controlling: Bool
    let state: (Bool) -> Void

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let owner: ScreenStream
        var loaded = false
        init(_ owner: ScreenStream) { self.owner = owner }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            owner.state(message.body as? String == "connected")
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(!loaded && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !loaded else { return }
            loaded = true
            // The bundled viewer uses top-level await, so load and start it in one async function.
            guard let resource = Bundle.herm.url(forResource: "RemoteScreen", withExtension: "js"),
                let js = try? String(contentsOf: resource, encoding: .utf8)
            else {
                owner.state(false)
                return
            }
            webView.callAsyncJavaScript(
                js + "\n;window.connectScreen(ticketURL)", arguments: ["ticketURL": owner.url.absoluteString],
                in: nil, in: .page
            ) { [weak self] result in
                if case .failure = result { self?.owner.state(false) }
            }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { owner.state(false) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "screen")
        let web = WKWebView(frame: .zero, configuration: config)
        web.underPageBackgroundColor = NSColor(Color.dockCanvas)
        web.navigationDelegate = context.coordinator
        web.loadHTMLString(
            """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'self' \(url.scheme ?? "wss")://\(url.host ?? ""):\(url.port ?? (url.scheme == "ws" ? 80 : 443)); img-src data: blob:; style-src 'unsafe-inline'">
            <style>body,html{margin:0;height:100%;overflow:hidden;background:transparent}</style><body></body>
            """, baseURL: base)
        return web
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        view.underPageBackgroundColor = NSColor(Color.dockCanvas)
        view.evaluateJavaScript("window.screenControl?.(\(controlling ? "true" : "false"))", completionHandler: nil)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "screen")
        view.evaluateJavaScript("window.stopScreen?.()", completionHandler: nil)
        view.stopLoading()
    }
}
