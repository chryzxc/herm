import AppIntents
import CryptoKit
import Foundation

struct HermIntentEntityID: Codable, Equatable {
    let gatewayID: String
    let profileID: String
    let resourceID: String

    static func gatewayKey(for settings: GatewayConnectionSettings) -> String {
        let parts: [String]
        switch settings.endpoint {
        case .local:
            return "local"
        case .url(let url):
            parts = [settings.mode.rawValue, url, settings.cloudOrganization, settings.authentication.rawValue]
        case .ssh(let host, let user, let port, let path, let profile):
            parts = [settings.mode.rawValue, host, user, String(port), path, profile]
        }
        let bytes = Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self).base64EncodedString()
    }

    static func decode(_ identifier: String) throws -> Self {
        guard identifier.utf8.count <= 4096, let data = Data(base64Encoded: identifier) else {
            throw HermIntentError.unavailable
        }
        guard let id = try? JSONDecoder().decode(Self.self, from: data),
            !id.gatewayID.isEmpty, !id.profileID.isEmpty, !id.resourceID.isEmpty
        else {
            throw HermIntentError.unavailable
        }
        return id
    }
}

struct HermProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Herm Project")
    static let defaultQuery = HermProjectQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct HermProjectQuery: EntityQuery {
    @MainActor func suggestedEntities() async throws -> [HermProjectEntity] {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        return try await delegate.intentProjects()
    }
    @MainActor func entities(for identifiers: [String]) async throws -> [HermProjectEntity] {
        let wanted = Set(identifiers)
        return try await suggestedEntities().filter { wanted.contains($0.id) }
    }
}

struct HermSessionEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Herm Session")
    static let defaultQuery = HermSessionQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct HermSessionQuery: EntityQuery {
    @MainActor func suggestedEntities() async throws -> [HermSessionEntity] {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        return try await delegate.intentSessions()
    }
    @MainActor func entities(for identifiers: [String]) async throws -> [HermSessionEntity] {
        let wanted = Set(identifiers)
        return try await suggestedEntities().filter { wanted.contains($0.id) }
    }
}

struct HermBotEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Herm Bot")
    static let defaultQuery = HermBotQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct HermBotQuery: EntityQuery {
    @MainActor func suggestedEntities() async throws -> [HermBotEntity] {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        return try await delegate.intentBots()
    }
    @MainActor func entities(for identifiers: [String]) async throws -> [HermBotEntity] {
        let wanted = Set(identifiers)
        return try await suggestedEntities().filter { wanted.contains($0.id) }
    }
}
