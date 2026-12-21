import SwiftUI

@MainActor
final class DockProfilePickerOrder: ObservableObject {
    private let defaults: UserDefaults
    private let key: String
    @Published private(set) var directoryIDs: [String: [String]]
    @Published private(set) var ids: [String]

    init(defaults: UserDefaults = .standard, key: String = "herm.sidebar.profilePickerOrder") {
        self.defaults = defaults
        self.key = key
        directoryIDs = defaults.dictionary(forKey: key + ".directory") as? [String: [String]] ?? [:]
        self.ids = defaults.stringArray(forKey: key) ?? []
    }

    /// Keep mixed rows in their slots while agent slots follow the shared picker order.
    func directoryOrder(_ keys: [String], parent: String?) -> [String] {
        guard let saved = directoryIDs[parent ?? ""] else { return keys }
        var remaining = Set(keys)
        var result = saved.filter { remaining.remove($0) != nil }
        result += keys.filter { remaining.contains($0) }
        var agents = keys.filter { $0.hasPrefix("bot:") }.makeIterator()
        return result.map { $0.hasPrefix("bot:") ? agents.next() ?? $0 : $0 }
    }

    func place(
        _ source: String, beside target: String?, after: Bool, siblings: [String], parent: String?, bots: [BotSummary]
    ) {
        guard source != target, target == nil || siblings.contains(where: { $0 == target }) else { return }
        var moved = siblings.filter { $0 != source }
        let index = target.flatMap { moved.firstIndex(of: $0) }.map { $0 + (after ? 1 : 0) } ?? moved.count
        moved.insert(source, at: index)
        let scope = parent ?? ""
        let visible = Set(moved)
        // Keep hidden siblings in their existing slots during a scoped reorder.
        var positions = moved.makeIterator()
        var merged = (directoryIDs[scope] ?? []).map { visible.contains($0) ? positions.next() ?? $0 : $0 }
        while let remaining = positions.next() { merged.append(remaining) }
        directoryIDs[scope] = merged
        defaults.set(directoryIDs, forKey: key + ".directory")
        guard source.hasPrefix("bot:") else { return }
        let agentIDs = moved.filter { $0.hasPrefix("bot:") }.map { String($0.dropFirst(4)) }
        let members = Set(agentIDs)
        var iterator = agentIDs.makeIterator()
        let next = ordered(bots).map { members.contains($0.id) ? iterator.next() ?? $0.id : $0.id }
        let known = Set(next)
        ids = next + ids.filter { !known.contains($0) }
        defaults.set(ids, forKey: key)
    }

    func ordered(_ bots: [BotSummary]) -> [BotSummary] {
        let visible = bots.filter { !$0.isHidden }
        let ranks = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return visible.enumerated().sorted {
            (ranks[$0.element.id] ?? ids.count + $0.offset) < (ranks[$1.element.id] ?? ids.count + $1.offset)
        }.map(\.element)
    }

    func move(_ id: String, by offset: Int, in bots: [BotSummary]) {
        let visible = ordered(bots)
        guard offset == -1 || offset == 1, let source = visible.firstIndex(where: { $0.id == id }),
            visible.indices.contains(source + offset)
        else { return }
        var moved = visible.map(\.id)
        moved.swapAt(source, source + offset)
        ids = moved + ids.filter { !moved.contains($0) }
        defaults.set(ids, forKey: key)
    }

    func move(_ id: String, relativeTo target: String, after: Bool, in bots: [BotSummary]) {
        var moved = ordered(bots).map(\.id)
        guard id != target, let source = moved.firstIndex(of: id), moved.contains(target) else { return }
        moved.remove(at: source)
        guard let destination = moved.firstIndex(of: target) else { return }
        moved.insert(id, at: destination + (after ? 1 : 0))
        ids = moved + ids.filter { !moved.contains($0) }
        defaults.set(ids, forKey: key)
    }
}

enum ChatListSort: String {
    case manual = "Manual order"
    case date = "Newest first"

    func agents(_ bots: [BotSummary]) -> [BotSummary] {
        guard self == .date else { return bots }
        return bots.sorted { $0.sidebarActivity() > $1.sidebarActivity() }
    }
}

extension BotSummary {
    func sidebarActivity(latest: Date? = nil) -> Date {
        max(lastActive ?? .distantPast, chat?.lastActive ?? .distantPast, latest ?? .distantPast)
    }
}
