import SwiftUI

struct GatewayVersionDetail: View {
    enum Source {
        case installed(String?)
        case runtime
    }

    let model: DockModel
    let source: Source
    let prefix: [String]

    @State private var connectionIdentity: UUID?

    var body: some View {
        switch source {
        case .installed(let version):
            Text((prefix + [HermesGatewayVersion.label(version)]).joined(separator: " · "))
        case .runtime:
            Group {
                if let gateway = model.gateway, let identity = connectionIdentity, gateway.isCurrentConnection(identity)
                {
                    RuntimeGatewayVersionDetail(client: gateway, identity: identity, prefix: prefix)
                        .id(identity)
                } else {
                    Text((prefix + [HermesGatewayVersion.label(nil)]).joined(separator: " · "))
                }
            }
            .onReceive(model.gatewayConnectionUpdates) { connectionIdentity = $0 }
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
                let value = await HermesGatewayVersion.read(from: client, connection: identity)
                guard !Task.isCancelled, client.isCurrentConnection(identity) else { return }
                version = value
            }
    }
}
