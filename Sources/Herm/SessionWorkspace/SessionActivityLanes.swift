import SwiftUI

/// Who worked when: one lane for Herm, one per Bot profile, one per subagent.
/// Built from the same rows as the waterfall; spans and marks are recorded timing only.
struct SessionActivityLanes: Sendable {
    struct Lane: Identifiable, Equatable, Sendable {
        enum Kind: Sendable { case main, bot, subagent }
        let id: String
        let name: String
        let kind: Kind
        var actors: [SessionCrewProjection.Actor]
        var actorIDs: Set<String> { Set(actors.map(\.id)) }
        /// Bot profile or subagent ID; seeds the face and lane hue.
        var identity: String { actors.first?.identity ?? id }
        var tone: DockAccentColor {
            switch kind {
            case .main: .violet
            case .bot: DockAccentColor.identity(for: identity)
            case .subagent: DockAccentColor.identity(for: String(id.trimmingPrefix("agent:")))
            }
        }
    }

    static let mainID = "lane:main"
    let lanes: [Lane]
    let ownerByRow: [String: String]
    private let laneIndexByActor: [String: Int]

    init(_ crew: SessionCrewProjection) {
        var lanes: [Lane] = []
        var index: [String: Int] = [:]
        for actor in crew.actors where !SessionCrewProjection.isDispatchRoot(actor.row) {
            let key: String
            let kind: Lane.Kind
            switch actor.row.kind {
            case .turn: (key, kind) = (Self.mainID, .main)
            case _ where actor.row.crewProfileID != nil: (key, kind) = ("lane:bot:" + actor.identity, .bot)
            default: (key, kind) = (actor.id, .subagent)
            }
            if let at = index[key] {
                lanes[at].actors.append(actor)
            } else {
                index[key] = lanes.count
                lanes.append(Lane(id: key, name: kind == .main ? "Herm" : actor.row.title, kind: kind, actors: [actor]))
            }
        }
        // Herm first, then by first recorded start; untimed lanes keep roster order at the end.
        let first = Dictionary(
            uniqueKeysWithValues: lanes.compactMap { lane in
                lane.actors.compactMap { $0.row.timing == .unavailable ? nil : $0.row.start }.min()
                    .map { (lane.id, $0) }
            })
        let sortedLanes = lanes.enumerated().sorted { a, b in
            if (a.element.kind == .main) != (b.element.kind == .main) { return a.element.kind == .main }
            switch (first[a.element.id], first[b.element.id]) {
            case (let x?, let y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        self.lanes = sortedLanes
        ownerByRow = crew.ownerByRow
        var laneIndexByActor: [String: Int] = [:]
        for (index, lane) in sortedLanes.enumerated() {
            for actor in lane.actors where laneIndexByActor[actor.id] == nil { laneIndexByActor[actor.id] = index }
        }
        self.laneIndexByActor = laneIndexByActor
    }

    func lane(owning rowID: String) -> Lane? {
        guard let owner = ownerByRow[rowID], let index = laneIndexByActor[owner] else { return nil }
        return lanes[index]
    }

    /// Rows that satisfy `keep`, plus their ancestors so the waterfall tree stays intact.
    static func scoped(_ rows: [SessionTraceRow], keep: (SessionTraceRow) -> Bool) -> [SessionTraceRow] {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var included = Set<String>()
        for row in rows where keep(row) {
            var cursor: String? = row.id
            while let id = cursor, included.insert(id).inserted { cursor = byID[id]?.parentID }
        }
        return rows.filter { included.contains($0.id) }
    }
}
