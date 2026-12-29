import SwiftUI

struct ContextContribution: Identifiable, Equatable {
    let id: String
    let label: String
    let tokens: Int
    let source: String

    static func tiles(_ values: [Self], in bounds: CGRect) -> [CGRect] {
        tiles(weights: values.map { Double(max(0, $0.tokens)) }, in: bounds)
    }

    static func tiles(weights: [Double], in bounds: CGRect) -> [CGRect] {
        var remainder = bounds
        var total = weights.reduce(0, +)
        return weights.map { weight in
            guard weight > 0, total > 0 else { return .zero }
            let horizontal = remainder.width >= remainder.height
            let length = horizontal ? remainder.width : remainder.height
            let split = remainder.divided(
                atDistance: length * weight / total, from: horizontal ? .minXEdge : .minYEdge)
            remainder = split.remainder
            total -= weight
            return split.slice
        }
    }
}

/// The RPC provides flat estimates, not parent-child relationships. Nest by token magnitude,
/// keeping category and file maps independent so overlapping estimates are never added together.
struct ContextBreakdown {
    struct Member: Identifiable {
        let index: Int
        let item: ContextContribution
        var id: Int { index }
    }

    struct Band: Identifiable {
        let id: Int
        let members: [Member]
        var tokens: Double { members.reduce(0.0) { $0 + Double($1.item.tokens) } }
        var label: String {
            let lower = Int("1" + String(repeating: "0", count: id - 1)) ?? 1
            let upper = Int(String(repeating: "9", count: id)) ?? Int.max
            return "\(lower.formatted())–\(upper.formatted())"
        }
    }

    let groups: [Band]
    var members: [Member] { groups.flatMap(\.members) }

    init(_ values: [ContextContribution]) {
        let positive = values.enumerated().compactMap { index, item in
            item.tokens > 0 ? Member(index: index, item: item) : nil
        }.sorted { $0.item.tokens > $1.item.tokens }
        groups = Dictionary(grouping: positive) { String($0.item.tokens).count }
            .map { Band(id: $0.key, members: $0.value) }.sorted { $0.id > $1.id }
    }

    func remaining(excluding indices: Set<Int>) -> Double {
        members.reduce(0.0) { sum, member in
            indices.contains(member.index) ? sum : sum + Double(member.item.tokens)
        }
    }
}
