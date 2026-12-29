import Foundation

/// Only successful branch operations, not a guess from titles or matching text.
@MainActor
struct AtlasBranch {
    let gateway: String
    let parent: ProfileScopedID
    let child: ProfileScopedID
    let row: Int?
    let count: Int
    static private(set) var recent: [Self] = []

    static func record(gateway: String, profile: String?, parent: String, child: String, row: Int?, count: Int) {
        guard parent != child else { return }
        recent.append(
            Self(
                gateway: gateway, parent: ProfileScopedID(profileID: profile, resourceID: parent),
                child: ProfileScopedID(profileID: profile, resourceID: child), row: row, count: count))
        if recent.count > 128 { recent.removeFirst() }
    }
}

struct AtlasAnswer: Identifiable, Sendable {
    let id: Int
    let text: String

    static func page(_ response: [String: Any], isolation: isolated (any Actor)? = #isolation) async throws -> (
        answers: [Self], advance: Int?
    ) {
        guard let rows = response["data"] as? [[String: Any]] ?? response["messages"] as? [[String: Any]] else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        let pagination = response["pagination"] as? [String: Any]
        let limit = pagination?["limit"] as? Int ?? 100
        let answers = rows.compactMap { row -> Self? in
            guard row["role"] as? String == "assistant", let id = ArtifactService.RowMarker.rowID(row),
                let text = row["content"] as? String ?? row["text"] as? String, !text.isEmpty
            else { return nil }
            return Self(id: id, text: text)
        }
        let advance = limit > 0 && rows.count >= limit ? rows.count : nil
        return (await previews(answers), advance)
    }

    // Only typed values cross isolation for the potentially expensive Unicode traversal.
    private static func previews(_ answers: [Self]) async -> [Self] {
        answers.reversed().map { answer in
            let prefix = answer.text.prefix(24_000)
            return Self(id: answer.id, text: String(prefix) + (prefix.endIndex == answer.text.endIndex ? "" : "…"))
        }
    }
}

@MainActor
struct AtlasSources {
    var board = ArtifactAtlas()
    var sessions: [UUID: HermesSession] = [:]
    var outputs: [UUID: ArtifactRecord] = [:]
    var messages: [UUID: AtlasAnswer] = [:]
    var origins: [UUID: UUID] = [:]

    mutating func chat(_ session: HermesSession, gateway: String) -> UUID {
        if let existing = sessions.first(where: { $0.value.scopedID == session.scopedID }) { return existing.key }
        let parent = AtlasBranch.recent.last { $0.gateway == gateway && $0.child == session.scopedID }?.parent
        let id = board.add(
            .chat, title: session.displayTitle, excerpt: session.displayPreview ?? "", reference: session.id,
            beside: sessions.first { $0.value.scopedID == parent }?.key)
        sessions[id] = session
        for fork in AtlasBranch.recent where fork.gateway == gateway {
            guard let parent = sessions.first(where: { $0.value.scopedID == fork.parent })?.key,
                let child = sessions.first(where: { $0.value.scopedID == fork.child })?.key
            else { continue }
            let detail = fork.row.map { "From message #\($0)" } ?? "Through stored turn \(fork.count)"
            board.record(.fork, from: parent, to: child, detail: detail)
        }
        return id
    }

    mutating func output(_ record: ArtifactRecord, session: HermesSession, gateway: String) -> UUID {
        if let existing = outputs.first(where: { $0.value.id == record.id }) { return existing.key }
        let parent = chat(session, gateway: gateway)
        let reference: String
        let excerpt: String
        if let generated = record.generated {
            let revision = generated.reference
            let message = revision.messageUID ?? revision.rowID.map(String.init) ?? "unavailable"
            reference = "\(session.id) / message \(message) / \(revision.surfaceID) / SHA256 \(revision.sourceDigest)"
            excerpt = String(generated.source.prefix(4_000)) + (generated.source.count > 4_000 ? "…" : "")
        } else {
            let resource =
                record.value.hasPrefix("data:")
                ? "Inline data: \(RichArtifactReference.digest(record.value))" : record.value
            reference = "\(session.id) / \(record.timestamp.ISO8601Format()) / \(resource)"
            excerpt = "Live reference, not a saved copy"
        }
        let id = board.add(.output, title: record.label, excerpt: excerpt, reference: reference, beside: parent)
        outputs[id] = record
        origins[id] = parent
        board.record(.output, from: parent, to: id)
        return id
    }

    mutating func answer(_ answer: AtlasAnswer, parent: UUID) -> UUID? {
        guard let session = sessions[parent] else { return nil }
        if let existing = messages.first(where: { origins[$0.key] == parent && $0.value.id == answer.id }) {
            return existing.key
        }
        let id = board.add(
            .answer, title: "\(session.displayTitle) · #\(answer.id)", excerpt: answer.text,
            reference: "\(session.id) / message #\(answer.id)", beside: parent)
        messages[id] = answer
        origins[id] = parent
        board.record(.reply, from: parent, to: id)
        for address in ArtifactAtlas.links(in: answer.text).prefix(12) {
            let source = board.add(
                .source, title: URL(string: address)?.host ?? "Linked source", reference: address, beside: id)
            board.record(.citation, from: source, to: id, detail: "Linked in message #\(answer.id)")
        }
        return id
    }

    mutating func remove(_ id: UUID) {
        // Keep the underlying session reference for any cards that still link back to it.
        if let session = sessions[id] {
            for (child, parent) in origins where parent == id {
                sourceChats[child] = session
            }
        }
        board.remove(id)
        sourceChats[id] = nil
        sessions[id] = nil
        outputs[id] = nil
        messages[id] = nil
        origins[id] = nil
    }

    private(set) var sourceChats: [UUID: HermesSession] = [:]
}
