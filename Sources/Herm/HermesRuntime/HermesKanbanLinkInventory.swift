import CoreFoundation
import Foundation

enum HermesKanbanLinkInventory {
    struct Invalid: Error {}
    struct Ambiguous: Error {}

    static func boardSlugs(_ response: [String: Any], includeArchived: Bool) throws -> [String] {
        guard let boards = response["boards"] as? [[String: Any]] else { throw Invalid() }
        var seen = Set<String>()
        var result: [String] = []
        for board in boards {
            guard let slug = board["slug"] as? String,
                !slug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                seen.insert(slug).inserted
            else { throw Invalid() }
            var archived = false
            if let raw = board["archived"] {
                guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw Invalid() }
                archived = value.boolValue
            }
            if includeArchived || !archived { result.append(slug) }
        }
        return result
    }

    static func rows(_ response: [String: Any], boardSlug: String) throws -> [[String: Any]] {
        guard let columns = response["columns"] as? [[String: Any]] else { throw Invalid() }
        var result: [[String: Any]] = []
        for column in columns {
            guard let tasks = column["tasks"] as? [[String: Any]] else { throw Invalid() }
            for var task in tasks {
                guard let id = task["id"] as? String,
                    !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw Invalid() }
                if let board = task["board_slug"] {
                    guard let board = board as? String, board == boardSlug else { throw Invalid() }
                } else {
                    task["board_slug"] = boardSlug
                }
                result.append(task)
            }
        }
        return result
    }
}
