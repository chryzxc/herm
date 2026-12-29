/// One gateway's reported folder and saved group memberships, never delegation.
struct AgentRelationship: Identifiable {
    enum ID: Hashable {
        case folder(String)
        case room(String)
    }

    let id: ID
    let name: String
    let peers: [BotSummary]

    static func branches(for bot: BotSummary, visible: [BotSummary], rooms: [GroupRoom]) -> [Self] {
        let others = visible.filter { $0.id != bot.id }
        guard !others.isEmpty else { return [] }
        var result: [Self] = []
        if let section = bot.sectionID, !section.isEmpty {
            let peers = others.filter { $0.sectionID == section }
            if !peers.isEmpty {
                result.append(Self(id: .folder(section), name: bot.sectionName ?? section, peers: peers))
            }
        }
        for room in rooms {
            let local = Set(room.members.compactMap { $0.isRemote ? nil : $0.profile })
            guard local.contains(bot.id) else { continue }
            let peers = others.filter { local.contains($0.id) }
            if !peers.isEmpty {
                result.append(Self(id: .room(room.id), name: room.name.isEmpty ? room.id : room.name, peers: peers))
            }
        }
        return result
    }
}
