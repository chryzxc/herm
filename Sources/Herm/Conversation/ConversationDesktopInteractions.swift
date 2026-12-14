import Combine

@MainActor
final class ConversationDesktopInteractions {
    @Published var card: HermesDesktopCardRequest?
    @Published var connection: HermesConnectionOperation?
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
