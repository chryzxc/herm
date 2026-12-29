import Foundation

/// A local view recipe; never stores task records or changes Kanban state.
struct TaskWorkFilter: Codable, Hashable {
    enum CreationOrder: String, CaseIterable, Codable {
        case newestFirst
        case oldestFirst

        var label: String {
            switch self {
            case .newestFirst: "Newest created first"
            case .oldestFirst: "Oldest created first"
            }
        }
    }

    var query = ""
    var owner: String?
    var status: String?
    var priority: String?
    var unassigned = false
    var creationOrder: CreationOrder?

    var hasFilters: Bool {
        !query.isEmpty || owner != nil || status != nil || priority != nil || unassigned
    }

    var normalized: Self {
        var result = self
        result.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    var statusScope: Self {
        var scope = normalized
        scope.status = nil
        return scope
    }

    mutating func toggleStatus(_ lane: String) {
        status = status == lane ? nil : lane
    }

    var label: String {
        [
            unassigned ? "Unassigned" : owner, status, priority.map { "Priority \($0)" },
            query.isEmpty ? nil : "“\(query)”",
            creationOrder?.label,
        ]
        .compactMap { $0 }.joined(separator: " · ")
    }

    func matches(title: String, id: String, assignee: String?, lane: String, rank: String?) -> Bool {
        (query.isEmpty || title.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query))
            && (!unassigned || assignee == nil) && (owner == nil || owner == assignee)
            && (status == nil || status == lane) && (priority == nil || priority == rank)
    }

    func ordered(_ tasks: [KanbanTaskSummary]) -> [KanbanTaskSummary] {
        guard let creationOrder else { return tasks }
        return tasks.sorted { lhs, rhs in
            guard let left = lhs.createdAt else { return false }
            guard let right = rhs.createdAt else { return true }
            return creationOrder == .newestFirst ? left > right : left < right
        }
    }
}
