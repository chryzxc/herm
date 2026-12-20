import Foundation

enum UsageModelRanking: String, CaseIterable {
    case tokens = "Tokens"
    case cost = "Cost"
    case calls = "API calls"
    case sessions = "Sessions"

    func value(_ model: TokenUsageReport.Model) -> Double {
        switch self {
        case .tokens: Double(model.totalTokens)
        case .cost: model.estimatedCost
        case .calls: Double(model.apiCalls)
        case .sessions: Double(model.sessions)
        }
    }

    func rows(_ models: [TokenUsageReport.Model], query: String) -> [TokenUsageReport.Model] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return models.filter { model in
            term.isEmpty || model.model.localizedStandardContains(term)
                || model.providers.contains { $0.localizedStandardContains(term) }
        }.sorted { lhs, rhs in
            let a = value(lhs)
            let b = value(rhs)
            return a == b ? lhs.model < rhs.model : a > b
        }
    }
}
