import SwiftUI

struct GatewayFilePreviewView: View {
    let client: HermesRPCClientProtocol
    let path: String
    let profileID: String?
    @State private var text: String?
    @State private var issue: String?

    var body: some View {
        Group {
            if let text {
                ScrollView {
                    Text(verbatim: text).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).dockPadding(10)
                }
            } else if let issue {
                Text(issue).dockFont(.body).foregroundStyle(Color.dockSecondaryText).dockPadding(10)
            } else {
                DockLoadingState(title: "Loading remote file…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: path) {
            do {
                let preview = try await HermesControlRPC(client: client).gatewayTextFile(
                    path: path, profileID: profileID)
                if !Task.isCancelled { text = preview }
            } catch {
                if !Task.isCancelled { issue = HermesDiagnosticsService.safeSummary(error.localizedDescription) }
            }
        }
    }
}
