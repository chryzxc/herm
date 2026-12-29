import SwiftUI

struct TerminalServiceSummary: View {
    let server: LocalPreviewServer
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: server.processName ?? "Process \(server.pid)")
                .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text(verbatim: (stale ? "Stale · " : "Reachable · ") + server.url.absoluteString)
                .monospaced().foregroundStyle(Color.dockSecondaryText).lineLimit(1).minimumScaleFactor(0.85)
        }
    }
}

struct BrowserResourceSummary: View {
    let title: String
    let resources: BrowserTabResources
    let suspendable: Bool

    var body: some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(resources.bytes), countStyle: .file)
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).fontWeight(.medium).lineLimit(1)
            Text("\(resources.nodes) nodes · \(resources.requests) resources · \(size)").monospacedDigit()
            if !suspendable {
                Text("Protected · idle static preview not verified").foregroundStyle(Color.dockSecondaryText)
            }
        }
    }
}
