import AppKit
import Foundation

extension DockModel {
    private func requireCurrentConnectionOperation(_ operation: HermesConnectionOperation) throws {
        guard sessionActionsReady, isHermesConnected, !isGatewayNetworkOffline,
            sessionID == operation.sessionID, desktopInteractions.connection == operation,
            !operation.settled, operation.deadline > .now
        else {
            throw NSError(
                domain: "Herm.Connection", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "This connection request is no longer available."])
        }
    }

    func respondToConnectionOperation(
        _ operation: HermesConnectionOperation, answer: HermesConnectionOperation.Answer
    ) async throws -> Bool {
        try requireCurrentConnectionOperation(operation)
        return try await HermesControlRPC(client: sessionRPCClient).respondToConnection(
            operation, answer: answer, profileID: sessionProfileID ?? profileScopeID)
    }

    func readConnectionDirectory(_ operation: HermesConnectionOperation) async throws -> [WorkflowConnector] {
        try requireCurrentConnectionOperation(operation)
        return try await connectionDirectoryRPC.connectors()
    }

    func startDirectoryConnection(
        _ operation: HermesConnectionOperation, connector: WorkflowConnector
    ) async throws -> WorkflowConnectorOperation {
        try requireCurrentConnectionOperation(operation)
        let account = try await connectionDirectoryRPC.connectConnector(connector.id, reconnect: false)
        try requireCurrentConnectionOperation(operation)
        if let url = account.url { try openDirectoryAuthorization(operation, url: url) }
        return account
    }

    func checkDirectoryConnection(
        _ operation: HermesConnectionOperation, id: String
    ) async throws -> WorkflowConnectorOperation {
        try requireCurrentConnectionOperation(operation)
        return try await connectionDirectoryRPC.connectorOperation(id)
    }

    func openDirectoryAuthorization(_ operation: HermesConnectionOperation, url: URL) throws {
        try requireCurrentConnectionOperation(operation)
        guard let verified = HermesWorkflowRPC.connectorLogoURL(url.absoluteString),
            NSWorkspace.shared.open(verified)
        else {
            throw NSError(
                domain: "Herm.Connection", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Couldn’t open the authorization page."])
        }
    }

    private var connectionDirectoryRPC: HermesWorkflowRPC {
        HermesControlRPC(client: sessionRPCClient).workflow(profileID: sessionProfileID ?? profileScopeID)
    }

    func retryConnectionAuthorization(
        _ operation: HermesConnectionOperation, target: HermesConnectionOperation.Target
    ) async throws {
        try requireCurrentConnectionOperation(operation)
        guard target.canRetryAuthorization, operation.targets.contains(target) else { return }
        let result = try await HermesControlRPC(client: sessionRPCClient).retryConnectionAuthorization(
            operation, target: target, profileID: sessionProfileID ?? profileScopeID,
            isCurrent: { (try? self.requireCurrentConnectionOperation(operation)) != nil })
        guard let result, (try? requireCurrentConnectionOperation(operation)) != nil else { return }
        desktopInteractions.connection = result
    }

    func openConnectionAuthorization(_ operation: HermesConnectionOperation, target: String) throws {
        try requireCurrentConnectionOperation(operation)
        guard let entry = operation.targets.first(where: { $0.id == target }),
            ["pending", "initiated"].contains(entry.state), entry.resolved != true,
            let url = entry.authorizationURL, NSWorkspace.shared.open(url)
        else {
            throw NSError(
                domain: "Herm.Connection", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Couldn’t open the authorization page."])
        }
    }
}
