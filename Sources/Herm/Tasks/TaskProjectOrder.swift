import Combine
import Foundation

/// Only the Tasks rail's presentation order is local.
@MainActor
final class TaskProjectOrder: ObservableObject {
    enum Row: Hashable, Codable, Sendable {
        case project(String)
        case noProject
    }

    private static let key = "herm.tasks.projectOrder"
    private let defaults: UserDefaults
    @Published private var orders: [String: [Row]]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        orders =
            defaults.data(forKey: Self.key).flatMap {
                try? JSONDecoder().decode([String: [Row]].self, from: $0)
            } ?? [:]
    }

    func ordered(_ rows: [Row], profile: String?) -> [Row] {
        let saved = orders[profile ?? ""] ?? []
        let visible = Set(rows)
        let ranked = Set(saved)
        return saved.filter { visible.contains($0) } + rows.filter { !ranked.contains($0) }
    }

    /// A row takes the target's slot, moving the intervening rows one position.
    @discardableResult
    func move(_ source: Row, to target: Row, in rows: [Row], profile: String?) -> Bool {
        var order = ordered(rows, profile: profile)
        guard source != target, let from = order.firstIndex(of: source), let to = order.firstIndex(of: target) else {
            return false
        }
        order.insert(order.remove(at: from), at: to)
        let visible = Set(rows)
        let key = profile ?? ""
        orders[key] = order + (orders[key] ?? []).filter { !visible.contains($0) }
        defaults.set(try? JSONEncoder().encode(orders), forKey: Self.key)
        return true
    }
}
