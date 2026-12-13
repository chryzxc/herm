import Foundation

/// The session ID shortcut stays cheap, but a shared ID may name several profiles.
struct SessionInventoryIndex {
    private(set) var first: [String: Int] = [:]
    private var others: [String: [Int]] = [:]

    init(_ rows: [HermesSession] = []) {
        first.reserveCapacity(rows.count)
        for index in rows.indices {
            let id = rows[index].id
            if first[id] == nil { first[id] = index } else { others[id, default: []].append(index) }
        }
    }

    func index(for id: String, matching matches: (Int) -> Bool) -> Int? {
        if let index = first[id], matches(index) { return index }
        return others[id]?.first(where: matches)
    }

    func addProfiles(for id: String, rows: [HermesSession], fallback: String, to profiles: inout Set<String>) {
        guard let index = first[id] else { return }
        profiles.insert(rows[index].profileID ?? fallback)
        if let others = others[id] {
            for index in others { profiles.insert(rows[index].profileID ?? fallback) }
        }
    }
}
