import SwiftUI
import WebKit

struct AgentScreen: View {
    let gateway: HermesGateway
    let profile: String
    let identity: UUID
    @Binding var presented: Bool
    @State private var stream: URL?
    @State private var viewer = ""
    @State private var connected = false
    @State private var controlling = false
    @State private var busy = false
    @State private var status = "Connecting…"
    @State private var leaseRevision = 0
    @State private var key = ""

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(profile).dockFont(.body, weight: .semibold)
                Text(status).foregroundStyle(Color.dockMetadataText)
                Spacer()
                if connected {
                    Button(controlling ? "Return control" : "Take control") { Task { await changeLease() } }
                        .disabled(busy)
                } else if !busy {
                    Button("Reconnect") { Task { await attach() } }
                }
                Button("Close") { presented = false }
            }.buttonStyle(.dockCompact)
            if let stream, let base = gateway.desktopBase {
                ScreenStream(url: stream, base: base, controlling: controlling) { active in
                    guard self.stream == stream else { return }
                    connected = active
                    status = active ? "Watching" : "Screen disconnected"
                    if !active { detach() }
                }.id(stream)
            } else {
                Spacer()
            }
        }.dockFont(.body).foregroundStyle(Color.dockPrimaryText).tint(Color.dockAccent)
            .dockPadding(12).background(Color.dockCanvas).frame(width: 880, height: 570)
            .task { await attach() }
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
                status = "Gateway disconnected"
                detach()
            }
            .onDisappear { detach() }
    }

    private func attach() async {
        guard !busy, gateway.isCurrentConnection(identity), let base = gateway.desktopBase else {
            status = "Reopen after connecting to a secure gateway."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let params = ["profile": profile]
            let state = try await gateway.request("display.status", params: params)
            guard state["supported"] as? Bool == true, state["installed"] as? Bool == true else {
                status = "Remote display is not installed or supported."
                return
            }
            if state["running"] as? Bool != true {
                guard gateway.isCurrentConnection(identity), presented else { return }
                _ = try await gateway.request("display.start", params: params)
            }
            guard gateway.isCurrentConnection(identity), presented else { return }
            let result = try await gateway.request("display.observe", params: params)
            guard let ticket = result["ticket"] as? String, let id = result["viewer_id"] as? String,
                let profileKey = result["profile_key"] as? String, gateway.isCurrentConnection(identity), presented
            else { throw CancellationError() }
            key = profileKey
            viewer = id
            stream = try DisplayLink.url(base, ticket: ticket)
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
                taking ? "display.lease.acquire" : "display.lease.release",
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
            _ = try? await gateway.request("display.lease.release", params: ["profile": profile, "viewer_id": id])
        }
    }

    private func detach() {
        if !viewer.isEmpty, controlling || busy { release(viewer) }
        viewer = ""
        key = ""
        stream = nil
        controlling = false
        connected = false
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
            webView.callAsyncJavaScript(
                "window.connectScreen(ticketURL)", arguments: ["ticketURL": owner.url.absoluteString],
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
        let js = Bundle.herm.url(forResource: "RemoteScreen", withExtension: "js").flatMap {
            try? String(contentsOf: $0, encoding: .utf8)
        }
        config.userContentController.addUserScript(
            WKUserScript(source: js ?? "", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "screen")
        let web = WKWebView(frame: .zero, configuration: config)
        web.underPageBackgroundColor = NSColor(Color.dockCanvas)
        web.navigationDelegate = context.coordinator
        web.loadHTMLString(
            """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'self' \(url.scheme ?? "wss")://\(url.host ?? ""):\(url.port ?? 443); img-src data: blob:; style-src 'unsafe-inline'">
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
