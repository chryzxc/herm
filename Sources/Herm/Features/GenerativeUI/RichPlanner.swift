import Foundation

/// Generated suggestions are immutable. The draft holds only the reader's changes.
struct RichPlanner: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: String
        var title: String
        var group: String?
        var detail: String?
        var minutes: Int?
    }

    var groups: [String]?
    let items: [Item]
    var sections: [String] { groups ?? ["To do"] }
    static let limit = 100

    func validate() -> Bool {
        let names = sections
        guard (1...14).contains(names.count), RichIdentity.unique(names),
            names.allSatisfy({ Self.validLine($0, limit: 64) }),
            items.count <= Self.limit, RichIdentity.unique(items.map(\.id))
        else { return false }
        return items.allSatisfy { item in
            Self.validLine(item.title, limit: 240)
                && (item.group.map(names.contains) ?? true)
                && (item.minutes.map { (1...1440).contains($0) } ?? true)
                && (item.detail?.count ?? 0) <= 1_000
        }
    }

    private static func validLine(_ text: String, limit: Int) -> Bool {
        !text.isEmpty && text.count <= limit && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    struct Draft: Codable, Equatable, Sendable {
        struct Edit: Codable, Equatable, Sendable {
            let title: String
            let minutes: Int?
        }
        var added: [String] = []
        var edits: [String: Edit] = [:]
        var moved: [String: Int] = [:]
        var removed: Set<String> = []
        var done: Set<String> = []
        var starred: Set<String> = []
    }

    enum Change {
        case add(String, group: Int, minutes: Int? = nil)
        case edit(String, title: String, minutes: Int?)
        case move(String, group: Int)
        case remove(String)
        case check(String, Bool)
        case star(String, Bool)
    }

    enum Filter {
        case all, open, done
    }

    func rows(_ draft: Draft, filter: Filter = .all) -> [[Item]] {
        let names = sections
        var result = Array(repeating: [Item](), count: names.count)
        let additions = draft.added.compactMap { id in draft.edits[id].map { Item(id: id, title: $0.title) } }
        for var item in items + additions where !draft.removed.contains(item.id) {
            if filter == .open && draft.done.contains(item.id) { continue }
            if filter == .done && !draft.done.contains(item.id) { continue }
            let index = draft.moved[item.id] ?? item.group.flatMap { names.firstIndex(of: $0) } ?? 0
            guard names.indices.contains(index) else { continue }
            if let edit = draft.edits[item.id] {
                item.title = edit.title
                item.minutes = edit.minutes
            }
            item.group = names[index]
            result[index].append(item)
        }
        return result.map { rows in
            rows.filter { draft.starred.contains($0.id) } + rows.filter { !draft.starred.contains($0.id) }
        }
    }

    func applying(_ change: Change, to draft: Draft) -> Draft? {
        var next = draft
        let ids = Set(items.map(\.id) + draft.added).subtracting(draft.removed)
        switch change {
        case .add(let text, let group, let minutes):
            guard ids.count < Self.limit, sections.indices.contains(group), let title = Self.input(text),
                (1...1440).contains(minutes ?? 1)
            else {
                return nil
            }
            let id = UUID().uuidString
            next.added.append(id)
            next.edits[id] = .init(title: title, minutes: minutes)
            next.moved[id] = group
        case .edit(let id, let text, let minutes):
            guard ids.contains(id), let title = Self.input(text), (1...1440).contains(minutes ?? 1) else { return nil }
            next.edits[id] = .init(title: title, minutes: minutes)
        case .move(let id, let group):
            guard ids.contains(id), sections.indices.contains(group) else { return nil }
            next.moved[id] = group
        case .remove(let id):
            guard ids.contains(id) else { return nil }
            if next.added.contains(id) { next.added.removeAll { $0 == id } } else { next.removed.insert(id) }
            next.edits[id] = nil
            next.moved[id] = nil
            next.done.remove(id)
            next.starred.remove(id)
        case .check(let id, let checked):
            guard ids.contains(id) else { return nil }
            if checked { next.done.insert(id) } else { next.done.remove(id) }
        case .star(let id, let starred):
            guard ids.contains(id) else { return nil }
            if starred { next.starred.insert(id) } else { next.starred.remove(id) }
        }
        return next
    }

    static func input(_ text: String) -> String? {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validLine(title, limit: 240), RichContentRedaction.text(title) == title else { return nil }
        return title
    }

    func text(_ draft: Draft = Draft(), checkedOnly: Bool = false) -> String {
        let groups = rows(draft, filter: checkedOnly ? .done : .all)
        return zip(sections, groups).compactMap { name, items -> String? in
            if checkedOnly && items.isEmpty { return nil }
            let lines = items.map { item in
                let mark = draft.done.contains(item.id) ? "[x]" : "[ ]"
                let star = draft.starred.contains(item.id) ? "★ " : ""
                let minutes = item.minutes.map { " (\($0) min)" } ?? ""
                let detail = item.detail.map { "\n  " + $0 } ?? ""
                return "- \(mark) \(star)\(item.title)\(minutes)\(detail)"
            }
            return ([name] + lines).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
