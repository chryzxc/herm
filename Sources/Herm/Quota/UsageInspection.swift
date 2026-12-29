import Foundation

/// Only session-start buckets have a date. Never slice whole-period billing by this range.
struct UsageInterval {
    let days: [TokenUsageReport.Day]
    let selection: ClosedRange<Date>?
    let records: [TokenUsageReport.Day]

    init(_ daily: [TokenUsageReport.Day], selection: ClosedRange<Date>?) {
        let buckets = Dictionary(daily.map { ($0.day, $0) }, uniquingKeysWith: { $1 })
        days = buckets.values.sorted { $0.day < $1.day }
        if let selection, buckets[selection.lowerBound] != nil, buckets[selection.upperBound] != nil {
            self.selection = selection
            records = days.filter { selection.contains($0.day) }
        } else {
            self.selection = nil
            records = days
        }
    }

    static func range(from start: Date, to end: Date, in days: [TokenUsageReport.Day]) -> ClosedRange<Date>? {
        guard days.contains(where: { $0.day == start }), days.contains(where: { $0.day == end }) else { return nil }
        return min(start, end)...max(start, end)
    }

    var input: Int { records.reduce(0) { $0 + $1.inputTokens } }
    var output: Int { records.reduce(0) { $0 + $1.outputTokens } }
    var cache: Int { records.reduce(0) { $0 + $1.cacheReadTokens } }
    var reasoning: Int { records.reduce(0) { $0 + $1.reasoningTokens } }
    var calls: Int { records.reduce(0) { $0 + $1.apiCalls } }
    var sessions: Int { records.reduce(0) { $0 + $1.sessions } }
    var cost: Double { records.reduce(0) { $0 + $1.estimatedCost } }
}

/// Resolve by identity, not cost rank or account order. Keep a surviving side in place.
struct ProviderPair<ID: Hashable>: Equatable {
    var first: ID?
    var second: ID?

    func selecting(_ id: ID, leading: Bool) -> Self {
        if leading { return Self(first: id, second: id == second ? first : second) }
        return Self(first: id == first ? second : first, second: id)
    }

    func resolved(in ids: [ID]) -> Self? {
        let right = second.flatMap { ids.contains($0) ? $0 : nil }
        guard let left = first.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first(where: { $0 != right }),
            let other = right.flatMap({ $0 != left ? $0 : nil }) ?? ids.first(where: { $0 != left })
        else { return nil }
        return Self(first: left, second: other)
    }
}
