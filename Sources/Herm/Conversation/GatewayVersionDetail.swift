import SwiftUI

struct GatewayVersionDetail: View {
    enum Source {
        case installed(String?)
        case runtime
    }

    let model: DockModel
    let source: Source
    let transport: String
    let isConnected: Bool

    @State private var connectionIdentity: UUID?

    var body: some View {
        switch source {
        case .installed(let version):
            Text(version != nil || isConnected ? detail(version) : transport)
        case .runtime where !isConnected:
            Text(transport)
        case .runtime:
            Group {
                if let gateway = model.gateway, let identity = connectionIdentity,
                    gateway.isCurrentConnection(identity)
                {
                    RuntimeGatewayVersionDetail(client: gateway, identity: identity, transport: transport)
                        .id(identity)
                } else {
                    Text(detail(nil))
                }
            }
            .onReceive(model.gatewayConnectionUpdates) { connectionIdentity = $0 }
        }
    }

    private func detail(_ version: String?) -> String {
        "\(transport) · \(HermesGatewayVersion.label(version))"
    }
}

private struct RuntimeGatewayVersionDetail: View {
    let client: HermesGateway
    let identity: UUID
    let transport: String
    @State private var version: String?

    var body: some View {
        Text("\(transport) · \(HermesGatewayVersion.label(version))")
            .task {
                let value = await HermesGatewayVersion.read(from: client, connection: identity)
                guard !Task.isCancelled, client.isCurrentConnection(identity) else { return }
                version = value
            }
    }
}
