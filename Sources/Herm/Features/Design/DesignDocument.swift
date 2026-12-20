import Foundation

/// Native artwork shared by the inspector and the headless Design command.
struct DesignNode: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case board, rect, ellipse, text }
    let id: String
    let kind: Kind
    let board: String?
    var x, y: CGFloat
    var width, height: CGFloat?
    var text, font: String?
    var fill: DockArtworkFill
    var size, radius: CGFloat?
    var bold: Bool?

    var frame: CGRect { CGRect(x: x, y: y, width: width ?? 0, height: height ?? 0) }

    var valid: Bool {
        guard !id.isEmpty, id.utf8.count <= 64,
            id.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }), abs(x) <= 50000, abs(y) <= 50000, (0...4096).contains(radius ?? 0)
        else { return false }
        if kind == .board || kind == .text {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        if kind == .text {
            return ["sans-serif", "serif", "monospace"].contains(font ?? "sans-serif") && (4...512).contains(size ?? 32)
                && (1...4096).contains(text?.unicodeScalars.count ?? 0)
        }
        return (1...8192).contains(width ?? 0) && (1...8192).contains(height ?? 0)
            && (kind != .board || (1...100).contains(text?.unicodeScalars.count ?? 0))
    }
}

struct DesignScene: Codable, Equatable, Sendable {
    let revision: Int
    let nodes: [DesignNode]
    let canUndo: Bool?
    let canRedo: Bool?

    // Keep drawing, selection, export and animation on the same ordered
    // snapshot. Only the original document fields cross the file boundary.
    private enum CodingKeys: CodingKey { case revision, nodes, canUndo, canRedo }
    let boards: [DesignNode]
    let bounds: CGRect
    private let positions: [String: Int]
    private let layersByBoard: [String: [DesignNode]]

    init(revision: Int, nodes: [DesignNode], canUndo: Bool?, canRedo: Bool?) {
        self.revision = revision
        self.nodes = nodes
        self.canUndo = canUndo
        self.canRedo = canRedo
        var positions: [String: Int] = [:]
        var layers: [String: [DesignNode]] = [:]
        var boards: [DesignNode] = []
        for (index, node) in nodes.enumerated() {
            positions[node.id] = index
            if node.kind == .board { boards.append(node) }
            if let parent = node.board { layers[parent, default: []].append(node) }
        }
        self.boards = boards
        self.bounds = boards.reduce(.null) { $0.union($1.frame) }
        self.positions = positions
        layersByBoard = layers
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let nodes = try fields.decode([DesignNode].self, forKey: .nodes)
        guard nodes.count <= 1000 else { throw CocoaError(.coderReadCorrupt) }
        try self.init(
            revision: fields.decode(Int.self, forKey: .revision), nodes: nodes,
            canUndo: fields.decodeIfPresent(Bool.self, forKey: .canUndo),
            canRedo: fields.decodeIfPresent(Bool.self, forKey: .canRedo))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.canUndo == rhs.canUndo && lhs.canRedo == rhs.canRedo
            && lhs.nodes == rhs.nodes
    }

    func node(_ id: String?) -> DesignNode? { id.flatMap { positions[$0] }.map { nodes[$0] } }
    func layers(on board: String) -> [DesignNode] { layersByBoard[board] ?? [] }

    func previewing(_ node: DesignNode) -> Self {
        var next = nodes
        if let index = positions[node.id] { next[index] = node } else { next.append(node) }
        return Self(revision: revision, nodes: next, canUndo: canUndo, canRedo: canRedo)
    }

    static func decode(_ data: Data) throws -> Self {
        let scene = try JSONDecoder().decode(Self.self, from: data)
        let parents = Set(scene.boards.map(\.id))
        guard scene.revision >= 0, scene.positions.count == scene.nodes.count,
            scene.nodes.allSatisfy({
                $0.valid && ($0.kind == .board ? $0.board == nil : parents.contains($0.board ?? ""))
            })
        else { throw CocoaError(.coderReadCorrupt) }
        return scene
    }
}

enum DesignHistory: String { case undo, redo }

enum DesignEdit: Sendable {
    case history(DesignHistory)
    case layer(DesignNode)
    case remove(String)
    case move(String, CGPoint)
    case text(String, String)
    case insertText(String, CGPoint, String)
    case board(String, CGPoint, String)

    func parameters() throws -> [String: Any] {
        let fields: [String: Any]
        switch self {
        case .history(let action): return ["history": action.rawValue]
        case .layer(let node):
            return ["changes": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(node))]]

        case .remove(let id): fields = ["id": id, "remove": true]
        case .move(let id, let point):
            fields = ["id": id, "x": point.x.rounded(), "y": point.y.rounded()]
        case .text(let id, let text):
            fields = ["id": id, "text": text]
        case .insertText(let board, let point, let text):
            fields = [
                "id": UUID().uuidString, "kind": "text", "board": board, "x": point.x, "y": point.y, "text": text,
            ]
        case .board(let id, let point, let title):
            fields = [
                "id": id, "kind": "board", "text": title, "x": point.x, "y": point.y,
                "width": 1200, "height": 800,
            ]
        }
        return ["changes": [fields]]
    }
}

enum DesignFailure: String, Error, LocalizedError {
    case conflict = "Canvas changed. Read the latest revision before editing."
    case invalid = "Invalid Design changes. Check layer fields, sizes and parent artboards."
    case limit = "Design exceeds the size limit."
    case unavailable = "Could not open the Design document."
    var errorDescription: String? { rawValue }
}

struct DesignDocument: Codable {
    var revision = 0
    var nodes: [DesignNode] = []
    var undo: [[DesignNode]] = []
    var redo: [[DesignNode]] = []

    var scene: DesignScene {
        DesignScene(revision: revision, nodes: nodes, canUndo: !undo.isEmpty, canRedo: !redo.isEmpty)
    }

    mutating func apply(_ fields: [String: Any], at expected: Int, agent: Bool) throws {
        guard expected == revision, revision < Int.max else { throw DesignFailure.conflict }
        let previous = nodes
        if !agent, let action = fields["history"] as? String {
            switch action {
            case "undo" where !undo.isEmpty:
                redo.append(nodes)
                nodes = undo.removeLast()
            case "redo" where !redo.isEmpty:
                undo.append(nodes)
                nodes = redo.removeLast()
            default: throw DesignFailure.conflict
            }
        } else {
            guard let changes = fields["changes"] as? [[String: Any]], (1...80).contains(changes.count)
            else { throw DesignFailure.invalid }
            var next = nodes
            for patch in changes { try Self.update(&next, patch) }
            let proposed = DesignScene(revision: revision, nodes: next, canUndo: nil, canRedo: nil)
            let data = try JSONEncoder().encode(proposed)
            guard data.count <= 500_000 else { throw DesignFailure.limit }
            nodes = try DesignScene.decode(data).nodes
            redo.removeAll()
            if agent {
                undo.removeAll()
            } else {
                undo = Array(undo.suffix(19)) + [previous]
            }
        }
        revision += 1
    }

    private static func update(_ nodes: inout [DesignNode], _ patch: [String: Any]) throws {
        guard let id = patch["id"] as? String else { throw DesignFailure.invalid }
        let index = nodes.firstIndex { $0.id == id }
        if patch["remove"] != nil {
            guard let index, patch.count == 2, let flag = patch["remove"] as? NSNumber,
                CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
                !nodes.contains(where: { $0.board == id })
            else { throw DesignFailure.invalid }
            nodes.remove(at: index)
            return
        }
        var fields: [String: Any] = [:]
        if let index {
            fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(nodes[index])) as? [String: Any] ?? [:]
        }
        fields.merge(patch) { _, new in new }
        guard let name = fields["kind"] as? String, let kind = DesignNode.Kind(rawValue: name),
            index.map({ nodes[$0].kind == kind }) ?? true
        else { throw DesignFailure.invalid }
        var allowed: Set<String> = ["id", "kind", "x", "y", "fill"]
        allowed.insert(kind == .board ? "text" : "board")
        allowed.formUnion(kind == .text ? ["text", "size", "bold", "font"] : ["width", "height"])
        if kind == .rect { allowed.insert("radius") }
        guard Set(fields.keys).isSubset(of: allowed), !fields.values.contains(where: { $0 is NSNull })
        else { throw DesignFailure.invalid }
        fields["x"] = fields["x"] ?? 0
        fields["y"] = fields["y"] ?? 0
        fields["fill"] = fields["fill"] ?? DockArtworkFill(kind == .board ? .white : .black).hex
        let node = try JSONDecoder().decode(DesignNode.self, from: JSONSerialization.data(withJSONObject: fields))
        guard node.valid else { throw DesignFailure.invalid }
        if let index { nodes[index] = node } else { nodes.append(node) }
    }
}
