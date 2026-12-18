import Foundation

struct HermesJourneyNode: Identifiable, Equatable {
    let id: String
    let label: String
    let kind: String
    let category: String?
    let state: String?
    let useCount: Int?
    var date: Date?
    var createdBy: String?
    var neighbors: Set<String> = []

    static func parse(_ output: String) -> [HermesJourneyNode] {
        guard let data = output.data(using: .utf8),
            let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let rows = value["nodes"] as? [[String: Any]]
        else { return [] }
        var links: [String: Set<String>] = [:]
        for edge in value["edges"] as? [[String: Any]] ?? [] {
            guard let a = edge["source"] as? String, let b = edge["target"] as? String, a != b else { continue }
            links[a, default: []].insert(b)
            links[b, default: []].insert(a)
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row["id"] as? String, seen.insert(id).inserted else { return nil }
            return HermesJourneyNode(
                id: id,
                label: (row["label"] as? String) ?? id,
                kind: (row["kind"] as? String) ?? "node",
                category: row["category"] as? String,
                state: row["state"] as? String,
                useCount: (row["useCount"] as? NSNumber)?.intValue,
                date: (row["timestamp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                createdBy: row["createdBy"] as? String, neighbors: links[id] ?? []
            )
        }
    }
}
