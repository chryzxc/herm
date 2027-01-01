import Foundation

/// Disposable projection of one review conversation; Hermes owns the messages.
@MainActor
final class ReviewGuideReplyModel: ObservableObject {
    @Published private(set) var reply: String?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private(set) var references: [ReviewGuideReference] = []
    private var documents: [DiffDocument] = []
    private var refreshing = false
    private var identity: String?
    private var generation = UUID()
    private weak var client: HermesRPCClientProtocol?

    func reset(session: HermesSession?) {
        let key = session.map { WorkspaceIdentity.session(profileID: $0.profileID, sessionID: $0.id) }
        guard key != identity else { return }
        identity = key
        clearReply()
    }

    private func clearReply() {
        generation = UUID()
        refreshing = false
        references = []
        documents = []
        reply = nil
        error = nil
        loading = false
    }

    func refresh(session: HermesSession, client: HermesRPCClientProtocol, documents: [DiffDocument] = []) async {
        if self.client !== client {
            self.client = client
            clearReply()
        }
        reset(session: session)
        guard !refreshing else { return }
        let token = generation
        refreshing = true
        if reply == nil { loading = true }
        defer {
            if generation == token {
                refreshing = false
                if loading { loading = false }
            }
        }
        do {
            let loaded = try await HermesReviewGuideReplyService(client: client).load(session)
            guard !Task.isCancelled, generation == token else { return }
            // A transient empty history must not erase a guide already displayed.
            if let text = loaded ?? reply, text != reply || self.documents != documents {
                self.documents = documents
                references = ReviewGuideReferences.valid(
                    in: GenerativeUIIntegration.plainText(text), documents: documents)
                reply = text
            }
            if error != nil { error = nil }
        } catch {
            guard !Task.isCancelled, generation == token else { return }
            let diagnostic = DockModel.safeUserDiagnostic(error.localizedDescription)
            if self.error != diagnostic { self.error = diagnostic }
        }
    }
}
