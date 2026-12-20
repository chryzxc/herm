import Foundation

struct WorkspaceAction: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case prompt, terminal, url }
    var id = UUID()
    var project: String?
    var title = ""
    var value = ""
    var key = ""
    var icon = "▶"
    var kind = Kind.prompt
    var promptID: UUID?
    mutating func linkPrompt(_ id: UUID) {
        kind = .prompt
        value = ""
        promptID = id
    }
    func hasPayload(availablePrompts: [UUID]) -> Bool {
        if kind == .prompt, let promptID { return availablePrompts.contains(promptID) }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (kind != .url || url != nil)
    }
    var canCopyCommand: Bool {
        kind == .terminal && promptID == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasPayload(availablePrompts: [])
    }
    func visible(in path: String?) -> Bool { project == nil || project == path }
    func conflicts(with actions: [Self]) -> Bool {
        !key.isEmpty && actions.contains { $0.id != id && $0.key == key && (project == nil || $0.visible(in: project)) }
    }
    var url: URL? { Self.webURL(value) }

    static func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()),
            url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}

struct ToolOrder: Codable {
    var order: [String] = []
    var favorites: [String] = []
    var hidden: [String] = []
    func sorted(_ keys: [String], reveal: Bool) -> [String] {
        let all = (order.filter(keys.contains) + keys.filter { !order.contains($0) }).filter {
            reveal || !hidden.contains($0)
        }
        return all.filter(favorites.contains) + all.filter { !favorites.contains($0) }
    }
}

func reviewStep<T: Equatable>(_ values: [T], current: T?, forward: Bool) -> T? {
    guard let current, let index = values.firstIndex(of: current) else { return forward ? values.first : values.last }
    return values[(index + (forward ? 1 : values.count - 1)) % values.count]
}
