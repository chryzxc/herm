import CoreGraphics
import Foundation

/// A disposable working set, not a second transcript or artifact store.
struct ArtifactAtlas {
    enum Kind: String {
        case chat = "Chat"
        case output = "Output"
        case answer = "Answer"
        case question = "Question"
        case finding = "Finding"
        case quote = "Quote"
        case source = "Source"
        case region = "Region"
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
        var annotation = ""
        var note: String { kind == .region ? title : annotation }
        var frame: CGRect { CGRect(x: center.x - 108, y: center.y - 56, width: 216, height: 112) }
    }

    enum Relation: String {
        case manual = "Manual"
        case supports = "Supports"
        case contradicts = "Contradicts"
        case output = "Output of chat"
        case fork = "Branch"
        case reply = "Message"
        case citation = "Cites"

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

    private(set) var cards: [Card] = []
    // Edges and regions resolve both endpoints on every pan and drag. Moving a card keeps its slot.
    private var positions: [UUID: Int] = [:]
    private(set) var edges: [Edge] = []
    var selection: [UUID] = [] {
        didSet {
            selectionOrder = Dictionary(
                selection.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
    private(set) var selectionOrder: [UUID: Int] = [:]
    private(set) var regions: [UUID: Set<UUID>] = [:]
    var selected: [Card] { selection.compactMap(card) }
    func card(_ id: UUID) -> Card? { positions[id].map { cards[$0] } }

    var bounds: CGRect {
        cards.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -12, dy: -12)
    }

    mutating func move(_ id: UUID, by translation: CGSize, scale: CGFloat) {
        guard scale.isFinite, scale > 0, let index = positions[id] else { return }
        cards[index].center.x += translation.width / scale
        cards[index].center.y += translation.height / scale
    }

    mutating func rename(_ id: UUID, to title: String) {
        guard let index = positions[id] else { return }
        cards[index].title = title
    }

    mutating func togglePin(_ id: UUID) {
        guard let index = positions[id] else { return }
        cards[index].pinned.toggle()
    }

    mutating func updateAnnotation(_ text: String, for id: UUID) {
        guard let index = positions[id] else { return }
        if cards[index].kind == .region {
            cards[index].title = text
        } else {
            cards[index].annotation = text
        }
    }

    @discardableResult
    mutating func add(
        _ kind: Kind, title: String, excerpt: String = "", reference: String = "", beside parent: UUID? = nil
    ) -> UUID {
        let index = cards.count
        var point = CGPoint(x: 140 + CGFloat(index % 3) * 328, y: 92 + CGFloat(index / 3) * 166)
        if let parent, let origin = card(parent)?.center {
            point = CGPoint(x: origin.x + 328, y: origin.y - 83)
        }
        while cards.contains(where: { abs($0.center.x - point.x) < 238 && abs($0.center.y - point.y) < 132 }) {
            point.y += 166
        }
        let item = Card(kind: kind, title: title, excerpt: excerpt, reference: reference, center: point)
        cards.append(item)
        positions[item.id] = index
        return item.id
    }

    mutating func remove(_ id: UUID) {
        guard let index = positions.removeValue(forKey: id) else { return }
        regions[id] = nil
        for key in regions.keys { regions[key]?.remove(id) }
        cards.remove(at: index)
        for slot in index..<cards.count { positions[cards[slot].id] = slot }
        selection.removeAll { $0 == id }
        edges.removeAll { $0.from == id || $0.to == id }
    }

    @discardableResult
    mutating func annotate(_ note: String) -> UUID? {
        let members = Set(selected.filter { $0.kind != .region }.map(\.id))
        guard !members.isEmpty else { return nil }
        let id = add(.region, title: note)
        regions[id] = members
        if let rect = regionBounds(id) {
            cards[cards.count - 1].center = CGPoint(x: rect.midX, y: rect.maxY + 68)
        }
        return id
    }

    func regionBounds(_ id: UUID) -> CGRect? {
        guard let members = regions[id], !members.isEmpty else { return nil }
        return members.compactMap(card).reduce(CGRect.null) { rect, item in
            rect.union(CGRect(x: item.center.x - 119, y: item.center.y - 66, width: 238, height: 132))
        }
    }

    static func links(in text: String) -> [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        var seen = Set<String>()
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, let range = Range(match.range, in: text),
                ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                text[range].lowercased().hasPrefix("http"), url.user == nil, url.password == nil,
                seen.insert(url.absoluteString).inserted
            else { return nil }
            return url.absoluteString
        }
    }

    mutating func cluster(_ name: String) {
        guard let origin = selection.lazy.compactMap(card).first?.center else { return }
        for (offset, id) in selection.enumerated() {
            guard let index = positions[id] else { continue }
            cards[index].group = name
            cards[index].center = CGPoint(
                x: origin.x + CGFloat(offset % 3) * 238, y: origin.y + CGFloat(offset / 3) * 132)
        }
    }

    var canCite: Bool {
        guard selection.count == 2, let source = card(selection[0]), card(selection[1])?.kind == .finding else {
            return false
        }
        return [.source, .quote, .answer, .output].contains(source.kind)
    }

    mutating func connect(_ relation: Relation) {
        guard !relation.recorded, selection.count == 2, !relation.evidence || canCite else { return }
        let from = selection[0]
        let to = selection[1]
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

    var unsourced: [UUID] {
        let cited = Set(edges.lazy.filter { $0.relation.evidence || $0.relation == .citation }.map(\.to))
        return cards.compactMap { $0.kind == .finding && !cited.contains($0.id) ? $0.id : nil }
    }

    var summary: String {
        guard !selection.isEmpty else { return "" }
        let citations = Dictionary(
            grouping: edges.lazy.filter {
                ($0.relation.evidence || $0.relation == .citation) && selectionOrder[$0.to] != nil
            }, by: \.to)
        var notes: [String] = []
        let lines = selected.map { item in
            let markers = (citations[item.id] ?? []).compactMap { edge -> String? in
                guard let source = card(edge.from) else { return nil }
                let marker = "[\(notes.count + 1)]"
                notes.append(
                    "\(marker) \(edge.relation.rawValue): \(source.title) \(source.reference)\n\(source.excerpt)")
                return marker
            }
            let suffix = markers.isEmpty && item.kind == .finding ? "No source" : markers.joined(separator: " ")
            let annotation = item.annotation.isEmpty ? "" : "\nAnnotation: \(item.annotation)"
            return "\(item.kind.rawValue): \(item.title) \(suffix)\n\(item.excerpt) \(item.reference)\(annotation)"
        }
        return (lines + notes).joined(separator: "\n\n")
    }

    var context: String {
        let links = edges.filter { selectionOrder[$0.from] != nil && selectionOrder[$0.to] != nil }.compactMap { edge in
            guard let a = card(edge.from), let b = card(edge.to) else { return nil as String? }
            return "\(a.title) → \(edge.relation.rawValue) → \(b.title) \(edge.detail)"
        }
        let notes = regions.compactMap { key, members -> String? in
            guard !members.isEmpty, members.allSatisfy({ selectionOrder[$0] != nil }), selectionOrder[key] == nil,
                let region = card(key)
            else { return nil }
            return "Region: \(region.title)"
        }
        return ([summary] + links + notes).joined(separator: "\n")
    }
}

/// The center is in board coordinates, independent of window and inspector size.
struct AtlasCamera: Equatable {
    var center: CGPoint
    var scale: CGFloat = 1

    static func fit(_ bounds: CGRect, in area: CGRect, limit: CGFloat = 1.25) -> Self {
        guard !bounds.isEmpty, !area.isEmpty else { return Self(center: .zero) }
        return Self(
            center: CGPoint(x: bounds.midX, y: bounds.midY),
            scale: min(limit, area.width / bounds.width, area.height / bounds.height))
    }

    func world(_ point: CGPoint, in area: CGRect) -> CGPoint {
        CGPoint(x: center.x + (point.x - area.midX) / scale, y: center.y + (point.y - area.midY) / scale)
    }

    func screen(_ point: CGPoint, in area: CGRect) -> CGPoint {
        CGPoint(x: area.midX + (point.x - center.x) * scale, y: area.midY + (point.y - center.y) * scale)
    }

    func screen(_ rect: CGRect, in area: CGRect) -> CGRect {
        CGRect(
            origin: screen(rect.origin, in: area),
            size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }

    func panned(_ delta: CGSize) -> Self {
        Self(center: CGPoint(x: center.x - delta.width / scale, y: center.y - delta.height / scale), scale: scale)
    }

    func zoomed(by factor: CGFloat, at point: CGPoint, in area: CGRect) -> Self {
        guard factor.isFinite, factor > 0 else { return self }
        let anchor = world(point, in: area)
        let next = Self(center: anchor, scale: min(4, max(min(scale, 0.05), scale * factor)))
        return next.panned(CGSize(width: point.x - area.midX, height: point.y - area.midY))
    }
}
