import Foundation

/// Presentation only: no titles, drafts, runtime handles or inspector contents.
struct NavigatorLayout: Codable, Equatable {
    struct Key: Codable, Hashable {
        let gateway: String?
        let profile: String?
        let session: String
    }

    var columns: [[Key]]
    var selections: [Key]
    var active: Int
    var shares: [CGFloat]

    func resolved(available: Set<Key>) -> Self {
        var remaining = available
        var result = Self(columns: [], selections: [], active: 0, shares: [])
        for (index, column) in columns.prefix(3).enumerated() {
            let kept = column.filter { remaining.remove($0) != nil }
            guard let first = kept.first else { continue }
            if active == index { result.active = result.columns.count }
            result.columns.append(kept)
            let selected = selections.indices.contains(index) ? selections[index] : first
            result.selections.append(kept.contains(selected) ? selected : first)
            let weight = shares.indices.contains(index) ? shares[index] : 1
            result.shares.append(weight > 0 && weight <= 1 ? weight : 1)
        }
        let total = result.shares.reduce(0, +)
        result.shares = result.shares.map { $0 / total }
        return result
    }

    /// Match the live split, stacking rather than compressing unreadable thumbnails.
    static func thumbnailWidths(_ weights: [CGFloat], width: CGFloat) -> [CGFloat] {
        guard !weights.isEmpty, width > 0 else { return [] }
        let available = width - CGFloat(weights.count - 1) * 8
        guard weights.count > 1, available >= CGFloat(weights.count) * 195 else { return [width] }
        return fit(weights, width: available, minimum: 195, lock: nil).map { $0 * available }
    }

    /// Preserve the locked point width, then distribute the remainder among readable neighbors.
    static func fit(_ shares: [CGFloat], width: CGFloat, minimum: CGFloat, lock: (Int, CGFloat)?) -> [CGFloat] {
        guard shares.count > 1, width > 0 else { return shares }
        let floor = min(1 / CGFloat(shares.count), minimum / width)
        var result = shares
        var remaining = shares.indices.map { $0 }
        var budget: CGFloat = 1
        if let (index, points) = lock, shares.indices.contains(index) {
            result[index] = min(max(points / width, floor), 1 - CGFloat(shares.count - 1) * floor)
            budget -= result[index]
            remaining.removeAll { $0 == index }
        }
        while !remaining.isEmpty {
            let weight = remaining.reduce(CGFloat.zero) { $0 + shares[$1] }
            for index in remaining {
                result[index] = weight > 0 ? budget * shares[index] / weight : budget / CGFloat(remaining.count)
            }
            guard let small = remaining.first(where: { result[$0] < floor }) else { break }
            result[small] = floor
            budget -= floor
            remaining.removeAll { $0 == small }
        }
        return result
    }
}
