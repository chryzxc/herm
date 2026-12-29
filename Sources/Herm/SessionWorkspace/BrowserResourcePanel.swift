import SwiftUI
import WebKit

struct BrowserResourcePanel: View {
    @ObservedObject var workspace: SessionBrowserWorkspace
    let visibleID: UUID
    var body: some View {
        let hidden = workspace.extras.filter { $0.id != visibleID && $0.hasWebView }
        VStack(alignment: .leading, spacing: 8) {
            Text("Hidden browser tabs").dockFont(.body, weight: .semibold)
            Text("Decoded resources reported by WebKit, not live memory. Agent tabs are protected.")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            if hidden.isEmpty {
                Text("No other loaded WebKit tabs.").dockFont(.body)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(hidden) { tab in
                            BrowserResourceRow(tab: tab)
                            Divider()
                        }
                    }
                }.frame(height: min(300, CGFloat(hidden.count) * 96))
            }
        }.frame(width: 350, alignment: .leading).dockPadding(12).dockMenuSurface()
    }
}

private struct BrowserResourceRow: View {
    @ObservedObject var tab: BrowserController
    @State private var resources: BrowserTabResources?
    @State private var checked = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tab.pageTitle.isEmpty ? "Browser" : tab.pageTitle).dockFont(.body, weight: .medium).lineLimit(1)
            if let resources {
                let size = ByteCountFormatter.string(fromByteCount: Int64(resources.bytes), countStyle: .file)
                Text("\(resources.nodes) nodes · \(resources.requests) resources · \(size)").dockFont(.metadata)
                if resources.idle && tab.canSuspendLocalPreview {
                    Button("Suspend static preview") {
                        busy = true
                        Task {
                            await tab.suspendLocalPreview(ifUnchanged: resources)
                            busy = false
                            self.resources = nil
                        }
                    }.buttonStyle(.dockSecondary).disabled(busy)
                } else {
                    Text("Protected · idle static preview not verified").dockFont(.metadata)
                }
            } else {
                Text(checked ? "Resource data unavailable" : "Checking resources…").dockFont(.metadata)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: tab.currentURL) {
            checked = false
            resources = nil
            if let web = tab.webView {
                let result = await BrowserTabResources.inspect(web)
                if !Task.isCancelled, tab.webView === web { resources = result }
            }
            checked = true
        }
    }
}
