import AppIntents
import Foundation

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
