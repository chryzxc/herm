import Foundation

extension RepositorySourceIndex {
    /// Resolve explicit relative ESM imports against the visible inventory, never a guessed module name.
    func target(for entry: Entry, inventory: Set<String>) -> String? {
        guard entry.dependency, ["js", "jsx", "ts", "tsx"].contains((path as NSString).pathExtension),
            let quote = entry.source.firstIndex(where: { $0 == "\"" || $0 == "'" })
        else { return nil }
        let tail = entry.source[entry.source.index(after: quote)...]
        guard let end = tail.firstIndex(of: entry.source[quote]) else { return nil }
        let relative = String(tail[..<end])
        guard relative.hasPrefix("./") || relative.hasPrefix("../") else { return nil }
        var parts = path.split(separator: "/").dropLast().map(String.init)
        for part in relative.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard parts.popLast() != nil else { return nil }
            } else {
                parts.append(String(part))
            }
        }
        let base = parts.joined(separator: "/")
        if inventory.contains(base) { return base }
        let suffixes = [".ts", ".tsx", ".js", ".jsx"]
        let matches = suffixes.flatMap { [base + $0, base + "/index" + $0] }.filter(inventory.contains)
        return matches.count == 1 ? matches.first : nil
    }

    static func dependents(of path: String, in indices: [String: Self], inventory: Set<String>) -> [String] {
        indices.values.filter { index in
            index.path != path && index.entries.contains { index.target(for: $0, inventory: inventory) == path }
        }.map(\.path).sorted()
    }
}
