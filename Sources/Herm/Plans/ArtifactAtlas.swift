import Foundation

/// A disposable working set, not a second transcript or artifact store.
struct ArtifactAtlas {
    enum Kind: String {
        case chat = "Chat", output = "Output", answer = "Answer", question = "Question"
        case finding = "Finding", quote = "Quote", source = "Source", region = "Region"
    }

    struct Card: Identifiable {
        let id = UUID()
        let kind: Kind
        var title: String
        let excerpt: String
        let reference: String
        var center: CGPoint
        var group = ""
        var pinned = false
    }

    enum Relation: String {
        case manual = "Manual", supports = "Supports", contradicts = "Contradicts"
        case output = "Output of chat", fork = "Branch", reply = "Message", citation = "Cites"

        var evidence: Bool { self == .supports || self == .contradicts }
        var recorded: Bool { self == .output || self == .fork || self == .reply || self == .citation }
    }

    struct Edge: Identifiable {
        let id = UUID()
        let from: UUID
        let to: UUID
        let relation: Relation
        let detail: String
    }

    var cards: [Card] = []
    private(set) var edges: [Edge] = []
    var selection: [UUID] = []
    var selected: [Card] { selection.compactMap(card) }
    func card(_ id: UUID) -> Card? { cards.first { $0.id == id } }

    @discardableResult
    mutating func add(_ kind: Kind, title: String, excerpt: String = "", reference: String = "") -> UUID {
        let index = cards.count
        let point = CGPoint(x: 140 + CGFloat(index % 3) * 270, y: 92 + CGFloat(index / 3) * 166)
        let item = Card(kind: kind, title: title, excerpt: excerpt, reference: reference, center: point)
        cards.append(item)
        return item.id
    }

    mutating func remove(_ id: UUID) {
        cards.removeAll { $0.id == id }
        selection.removeAll { $0 == id }
        edges.removeAll { $0.from == id || $0.to == id }
    }

    mutating func cluster(_ name: String) {
        guard let origin = selected.first?.center else { return }
        for (offset, id) in selection.enumerated() {
            guard let index = cards.firstIndex(where: { $0.id == id }) else { continue }
            cards[index].group = name
            cards[index].center = CGPoint(
                x: origin.x + CGFloat(offset % 3) * 238, y: origin.y + CGFloat(offset / 3) * 132)
        }
    }

    var canCite: Bool {
        selected.count == 2 && selected.last?.kind == .finding
            && [.source, .quote, .answer, .output].contains(selected[0].kind)
    }

    mutating func connect(_ relation: Relation) {
        guard !relation.recorded, selection.count == 2, !relation.evidence || canCite else { return }
        let from = selection[0], to = selection[1]
        edges.removeAll { !$0.relation.recorded && $0.from == from && $0.to == to }
        edges.append(Edge(from: from, to: to, relation: relation, detail: ""))
    }

    mutating func record(_ relation: Relation, from: UUID, to: UUID, detail: String = "") {
        guard relation.recorded, from != to, card(from) != nil, card(to) != nil,
            !edges.contains(where: { $0.from == from && $0.to == to && $0.relation == relation })
        else { return }
        edges.append(Edge(from: from, to: to, relation: relation, detail: detail))
    }

    mutating func unlink(_ id: UUID) { edges.removeAll { $0.id == id && !$0.relation.recorded } }

    func citations(_ id: UUID) -> [Edge] {
        edges.filter { $0.to == id && ($0.relation.evidence || $0.relation == .citation) }
    }

    var unsourced: [UUID] {
        cards.filter { $0.kind == .finding && citations($0.id).isEmpty }.map(\.id)
    }

    var summary: String {
        var notes: [String] = []
        let lines = selected.map { item in
            let markers = citations(item.id).compactMap { edge -> String? in
                guard let source = card(edge.from) else { return nil }
                let marker = "[\(notes.count + 1)]"
                notes.append("\(marker) \(edge.relation.rawValue): \(source.title) \(source.reference)\n\(source.excerpt)")
                return marker
            }
            let suffix = markers.isEmpty && item.kind == .finding ? "No source" : markers.joined(separator: " ")
            return "\(item.kind.rawValue): \(item.title) \(suffix)\n\(item.excerpt) \(item.reference)"
        }
        return (lines + notes).joined(separator: "\n\n")
    }

    var context: String {
        let links = edges.filter { selection.contains($0.from) && selection.contains($0.to) }.compactMap { edge in
            guard let a = card(edge.from), let b = card(edge.to) else { return nil as String? }
            return "\(a.title) → \(edge.relation.rawValue) → \(b.title) \(edge.detail)"
        }
        return ([summary] + links).joined(separator: "\n")
    }
}
