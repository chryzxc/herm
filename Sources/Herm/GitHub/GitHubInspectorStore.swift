import SwiftUI

/// Disposable, session-scoped detail state; global GitHub lists keep their own selection.
@MainActor
final class GitHubInspectorStore: ObservableObject {
    @MainActor
    final class Item {
        private let transport: any GitHubIssueTransport
        private(set) lazy var pullRequests = PullRequestCenterModel(
            api: PullRequestCenterAPI(transport: transport), details: .shared)
        private(set) lazy var issues = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))

        init(transport: any GitHubIssueTransport) {
            self.transport = transport
        }
        var reference: GitHubItemReference?
        var generation = UUID()
    }

    @Published private(set) var revision = UUID()
    @Published private(set) var opening: [String: GitHubItemReference] = [:]
    private let transport: any GitHubIssueTransport

    init(transport: any GitHubIssueTransport = URLSession(configuration: .ephemeral)) {
        self.transport = transport
    }

    private var items: [String: Item] = [:]

    func item(for session: String) -> Item? { items[session] }

    func open(_ reference: GitHubItemReference, session: String) async -> Bool {
        guard opening[session] == nil else { return false }
        opening[session] = reference
        defer { opening[session] = nil }
        let item = items[session] ?? Item(transport: transport)
        let generation = UUID()
        item.generation = generation
        let opened: Bool
        if reference.kind == .pullRequest {
            opened = await item.pullRequests.open(reference)
        } else {
            opened = await item.issues.open(reference)
        }
        guard opened, item.generation == generation, !Task.isCancelled else { return false }
        item.reference = reference
        items[session] = item
        revision = UUID()
        return true
    }
}

struct GitHubInspectorOpeningNotice: View {
    let store: GitHubInspectorStore
    let session: String

    var body: some View {
        DockObservedPane(model: store) { store in
            if let reference = store.opening[session] {
                HStack(spacing: 6) {
                    DockLoadingIndicator().controlSize(.small)
                    Text("Opening \(reference.kind == .pullRequest ? "pull request" : "issue") \(reference.title)…")
                        .dockFont(.body)
                        .lineLimit(2)
                }
                .dockPadding(10)
                .dockFloatingSurface(
                    RoundedRectangle(cornerRadius: DockLayout.controlRadius), tint: .dockSurface2,
                    stroke: .dockBorderLight
                )
                .dockPadding(12)
                .accessibilityElement(children: .combine)
                .allowsHitTesting(false)
            }
        }
    }
}
