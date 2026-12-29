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
            let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return parse(value, profile: nil)
    }

    static func parse(_ value: [String: Any], profile: String?) -> [HermesJourneyNode] {
        guard let rows = value["nodes"] as? [[String: Any]] else { return [] }
        let owner = profile ?? value["profile"] as? String ?? "default"
        func belongs(_ row: [String: Any]) -> Bool {
            for key in ["profile", "profile_id", "profileID"] where row[key] != nil {
                if row[key] as? String != owner { return false }
            }
            return true
        }
        guard belongs(value) else { return [] }
        let excluded = Set(rows.filter { !belongs($0) }.compactMap { $0["id"] as? String })
        let ids = Set(rows.compactMap { $0["id"] as? String }).subtracting(excluded)
        var links: [String: Set<String>] = [:]
        for edge in value["edges"] as? [[String: Any]] ?? [] where belongs(edge) {
            guard let a = edge["source"] as? String, let b = edge["target"] as? String,
                a != b, ids.contains(a), ids.contains(b)
            else { continue }
            links[a, default: []].insert(b)
            links[b, default: []].insert(a)
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row["id"] as? String, !id.isEmpty, ids.contains(id), seen.insert(id).inserted else {
                return nil
            }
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
