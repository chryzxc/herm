import SwiftUI

struct GatewayVersionDetail: View {
    enum Source {
        case installed(String?)
        case runtime
    }

    @ObservedObject var model: DockModel
    let source: Source
    let prefix: [String]

    @MainActor static func read(client: HermesGateway, identity: UUID) async -> String? {
        guard !Task.isCancelled, client.isCurrentConnection(identity) else { return nil }
        let value = await HermesGatewayVersion.read(from: client)
        guard !Task.isCancelled, client.isCurrentConnection(identity) else { return nil }
        return value
    }

    var body: some View {
        switch source {
        case .installed(let version):
            Text((prefix + [HermesGatewayVersion.label(version)]).joined(separator: " · "))
        case .runtime:
            if model.isHermesConnected, let gateway = model.gateway, let identity = model.gatewayConnectionIdentity,
                gateway.isCurrentConnection(identity)
            {
                RuntimeGatewayVersionDetail(client: gateway, identity: identity, prefix: prefix)
                    .id(identity)
            } else {
                Text((prefix + [HermesGatewayVersion.label(nil)]).joined(separator: " · "))
            }
        }
    }
}

private struct RuntimeGatewayVersionDetail: View {
    let client: HermesGateway
    let identity: UUID
    let prefix: [String]
    @State private var version: String?

    var body: some View {
        Text((prefix + [HermesGatewayVersion.label(version)]).joined(separator: " · "))
            .task {
                let value = await GatewayVersionDetail.read(client: client, identity: identity)
                guard !Task.isCancelled, client.isCurrentConnection(identity) else { return }
                version = value
            }
    }
}
