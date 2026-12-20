import SwiftUI

struct GatewayFilePreviewView: View {
    let client: HermesRPCClientProtocol
    let path: String
    let profileID: String?
    @State private var text: String?
    @State private var issue: String?

    var body: some View {
        Group {
            if let text, !text.isEmpty {
                ScrollView {
                    Text(verbatim: text)
                        .dockFont(.body, design: .monospaced)
                        .foregroundStyle(Color.dockPrimaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dockPadding(DockSpacing.inspectorInset)
                }
            } else if let issue {
                DockEmptyState(title: "Remote file unavailable", detail: issue, icon: .warning)
                    .dockPadding(DockSpacing.inspectorInset)
            } else if text != nil {
                DockEmptyState(title: "This file is empty", icon: .fileText)
                    .dockPadding(DockSpacing.inspectorInset)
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
