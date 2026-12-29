import Foundation

enum ReviewRelationships {
    /// Only standalone declarations count; mentions and fenced examples are not ordering constraints.
    static func dependencies(_ body: String) -> [Int] {
        var result: [Int] = []
        var fence: Character?
        for row in body.prefix(65_536).split(separator: "\n") {
            let line = row.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                if fence == nil { fence = line.first } else if fence == line.first { fence = nil }
                continue
            }
            guard fence == nil,
                let prefix = ["depends on ", "depends on:", "depends-on:", "blocked by:"]
                    .first(where: { line.hasPrefix($0) })
            else { continue }
            let values = line.dropFirst(prefix.count).split { $0 == "," || $0.isWhitespace }
            for token in values where token.first == "#" {
                if let number = Int(token.dropFirst()), number > 0, !result.contains(number) { result.append(number) }
            }
        }
        return result
    }

    static func order(_ edges: [Int: [Int]]) -> (ordered: [Int], blocked: [Int]) {
        var remaining = Set(edges.keys)
        var ordered: [Int] = []
        var done = Set<Int>()
        while !remaining.isEmpty {
            let batch = remaining.filter { (edges[$0] ?? []).allSatisfy(done.contains) }.sorted()
            if batch.isEmpty { break }
            ordered += batch
            remaining.subtract(batch)
            done.formUnion(batch)
        }
        return (ordered, remaining.sorted())
    }
}
