import Foundation

struct HermesGatewayVersion: Decodable {
    let displayVersion: String?
    let version: String?

    private enum CodingKeys: String, CodingKey {
        case displayVersion, version
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        displayVersion = try? values.decode(String.self, forKey: .displayVersion)
        version = try? values.decode(String.self, forKey: .version)
    }

    @MainActor static func read(from client: HermesRPCClientProtocol) async -> String? {
        guard let data = try? await client.fetchHTTPData("/api/health", timeout: 5),
            let health = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        return [health.displayVersion, health.version].compactMap { value in
            value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
    }

    @MainActor static func read(from client: HermesGateway, connection: UUID) async -> String? {
        guard !Task.isCancelled, client.isCurrentConnection(connection) else { return nil }
        let version = await read(from: client)
        guard !Task.isCancelled, client.isCurrentConnection(connection) else { return nil }
        return version
    }

    static func label(_ version: String?) -> String {
        version.map { "Hermes \($0)" } ?? "Version unavailable"
    }
}
