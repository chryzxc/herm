import Foundation

/// A local view recipe; never stores task records or changes Kanban state.
struct TaskWorkFilter: Codable, Hashable {
    var query = ""
    var owner: String?
    var status: String?
    var priority: String?
    var unassigned = false

    var normalized: Self {
        var result = self
        result.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    var label: String {
        [
            unassigned ? "Unassigned" : owner, status, priority.map { "Priority \($0)" },
            query.isEmpty ? nil : "“\(query)”",
        ]
        .compactMap { $0 }.joined(separator: " · ")
    }

    func matches(title: String, id: String, assignee: String?, lane: String, rank: String?) -> Bool {
        (query.isEmpty || title.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query))
            && (!unassigned || assignee == nil) && (owner == nil || owner == assignee)
            && (status == nil || status == lane) && (priority == nil || priority == rank)
    }
}
