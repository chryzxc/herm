import SwiftUI
import WebKit

/// No file base URL, page scripts, external resources, link navigation or persistent storage.
struct WorkingCopyPreview: NSViewRepresentable {
    let html: String
    func makeCoordinator() -> Delegate { Delegate() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'"
        view.loadHTMLString("<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">" + html, baseURL: nil)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    final class Delegate: NSObject, WKNavigationDelegate {
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(
                action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true
                    ? .allow : .cancel)
        }
    }
}

struct WorkingCopyControl: View {
    let root: String
    let path: String
    @Binding var preview: String?
    @State private var available = false
    @State private var failed = false

    var body: some View {
        Group {
            if available {
                Button(preview == nil ? "Preview working copy" : "Hide working copy") {
                    if preview != nil {
                        preview = nil
                        return
                    }
                    Task {
                        let document = await RepositoryService.loadDocument(path: root, filePath: path)
                        guard available else { return }
                        preview = document?.contents
                        failed = document == nil
                    }
                }.buttonStyle(.dockSecondary)
            }
            if failed { Text("Working copy unavailable").dockFont(.metadata) }
        }
        .task(id: root + "/" + path) {
            available = false
            let valid = await RepositoryService.loadDocument(path: root, filePath: path) != nil
            if !Task.isCancelled { available = valid }
        }
        .onDisappear { available = false }
    }
}
