import Foundation

/// The wire document belongs to the bundled Herm tools in the active Hermes profile.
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
            return (4...512).contains(size ?? 32) && (1...4096).contains(text?.unicodeScalars.count ?? 0)
        }
        return (1...8192).contains(width ?? 0) && (1...8192).contains(height ?? 0)
            && (kind != .board || (1...100).contains(text?.unicodeScalars.count ?? 0))
    }
}

struct DesignScene: Decodable, Equatable, Sendable {
    let revision: Int
    var nodes: [DesignNode]
    let canUndo: Bool?
    let canRedo: Bool?
    var boards: [DesignNode] { nodes.filter { $0.kind == .board } }
    var bounds: CGRect { boards.reduce(.null) { $0.union($1.frame) } }
    func node(_ id: String?) -> DesignNode? { nodes.first { $0.id == id } }

    static func decode(_ data: Data) throws -> Self {
        let scene = try JSONDecoder().decode(Self.self, from: data)
        let parents = Set(scene.boards.map(\.id))
        guard scene.revision >= 0, scene.nodes.count <= 1000,
            Set(scene.nodes.map(\.id)).count == scene.nodes.count,
            scene.nodes.allSatisfy({
                $0.valid && ($0.kind == .board ? $0.board == nil : parents.contains($0.board ?? ""))
            })
        else { throw CocoaError(.coderReadCorrupt) }
        return scene
    }
}

enum DesignHistory: String { case undo, redo }

enum DesignEdit {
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

@MainActor
struct HermesDesignRPC {
    let client: HermesRPCClientProtocol
    let session: String
    let profile: String

    static func committed(_ result: String) -> Bool {
        struct Receipt: Decodable {
            let revision: Int
            let schema: String
        }
        guard result.utf8.count < 4096,
            let receipt = try? JSONDecoder().decode(Receipt.self, from: Data(result.utf8))
        else { return false }
        return receipt.schema == "herm.design.v1" && receipt.revision > 0
    }

    func read(since: Int?) async throws -> DesignScene? {
        var params: [String: Any] = ["session_id": session, "profile": profile]
        params["since"] = since
        let response = try await client.request("plugin.herm.design.read", params: params)
        if let since, response["revision"] as? Int == since, response["nodes"] == nil { return nil }
        let data = try JSONSerialization.data(withJSONObject: response)
        return try await Task.detached(priority: .userInitiated) { try DesignScene.decode(data) }.value
    }

    func apply(_ edit: DesignEdit, revision: Int) async throws -> Bool {
        var params = try edit.parameters()
        params["session_id"] = session
        params["profile"] = profile
        params["revision"] = revision
        let response = try await client.request("plugin.herm.design.apply", params: params)
        if response["error"] != nil { return false }
        guard response["schema"] as? String == "herm.design.v1",
            let next = response["revision"] as? Int, next > 0, next - 1 == revision
        else { throw CocoaError(.coderReadCorrupt) }
        return true
    }
}
