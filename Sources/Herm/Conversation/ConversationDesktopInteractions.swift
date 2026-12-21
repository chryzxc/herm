import Combine

@MainActor
final class ConversationDesktopInteractions {
    private let changed: () -> Void
    private var expiry: Task<Void, Never>?

    init(changed: @escaping () -> Void = {}) { self.changed = changed }

    @Published var card: HermesDesktopCardRequest? {
        didSet { if oldValue != card { changed() } }
    }
    @Published var connection: HermesConnectionOperation? {
        didSet {
            guard oldValue != connection else { return }
            expiry?.cancel()
            changed()
            guard let connection, !connection.settled, connection.deadline > .now else { return }
            let delay = connection.deadline.timeIntervalSinceNow
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.changed()
            }
        }
    }

    var pendingRequestID: String? {
        if let card { return card.id }
        guard let connection, !connection.settled, connection.deadline > .now else { return nil }
        return connection.id
    }
}

extension DockModel {
    func answerDesktopCard(_ request: HermesDesktopCardRequest, answer: HermesDesktopCardRequest.Answer) async throws {
        guard sessionActionsReady, isHermesConnected, !isGatewayNetworkOffline, desktopInteractions.card == request,
            let result = request.result(for: answer)
        else { return }
        let generation = sessionResumeGeneration
        try await sessionRPCClient.answerServerRequest(id: request.id, result: result)
        if generation == sessionResumeGeneration && desktopInteractions.card == request {
            desktopInteractions.card = nil
        }
    }
}
