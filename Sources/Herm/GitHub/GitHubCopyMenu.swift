import SwiftUI

struct GitHubCopyMenu: View {
    let reference: GitHubItemReference
    @State private var confirmation: UUID?

    var body: some View {
        DockMenu {
            Button("Copy number", icon: .copy) { copy(String(reference.number)) }
            Button("Copy repository#number", icon: .copy) { copy(reference.title) }
            if let link = reference.copyLink {
                Button("Copy link", icon: .link) { copy(link) }
                Button("Copy Markdown link", icon: .link) { copy("[\(reference.title)](\(link))") }
            }
        } label: {
            DockIconButtonLabel(icon: confirmation == nil ? .copy : .check, size: 28)
        }
        .fixedSize()
        .help(confirmation == nil ? "Copy \(reference.title)" : "Copied")
        .accessibilityLabel("Copy \(reference.title)")
        .accessibilityValue(confirmation == nil ? "" : "Copied")
        .onChange(of: reference) { confirmation = nil }
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { confirmation = nil }
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        confirmation = NSPasteboard.general.setString(value, forType: .string) ? UUID() : nil
    }
}

extension GitHubItemReference {
    /// Build from identity, never from the page's authenticated or redirected URL.
    var copyLink: String? {
        guard number > 0, repository.webURL.host?.lowercased() == "github.com",
            [repository.owner, repository.name].allSatisfy({ part in
                !part.isEmpty && part != "." && part != ".."
                    && part.allSatisfy {
                        $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
                    }
            })
        else { return nil }
        return "https://github.com/\(repository.id)/\(kind == .issue ? "issues" : "pull")/\(number)"
    }
}
