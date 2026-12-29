import SwiftUI

/// The graph contains summaries. Request the bounded body only on explicit disclosure.
struct KnowledgeMemoryReader: View {
    let read: @MainActor () async throws -> String
    @State private var revealed = false
    @State private var content: String?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(revealed ? "Hide memory" : "Read memory") {
                revealed.toggle()
                content = nil
                failed = false
            }.buttonStyle(.dockSecondary)
            if revealed {
                if let content {
                    Text(verbatim: content.isEmpty ? "This memory is empty." : content)
                        .textSelection(.enabled).privacySensitive()
                } else if failed {
                    Text("Memory unavailable. Hide and reopen it to try again.")
                        .foregroundStyle(Color.dockSecondaryText)
                } else {
                    DockLoadingIndicator("Opening memory…")
                        .task {
                            do {
                                let body = try await read()
                                if !Task.isCancelled { content = body }
                            } catch {
                                if !Task.isCancelled { failed = true }
                            }
                        }
                }
            }
        }
        .onDisappear {
            revealed = false
            content = nil
        }
    }
}
