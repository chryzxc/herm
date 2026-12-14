import CryptoKit
import Darwin
import Foundation

/// Herm owns artwork, not the chat. Both processes lock the same stable sidecar
/// because replacing the document atomically changes the document inode.
struct DesignFile: Sendable {
    let key: String
    let root: URL

    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "Herm/Design", directoryHint: .isDirectory)
    }

    init(profile: String, session: String, root: URL = directory) {
        self.key = SHA256.hash(data: Data((profile + "\u{0}" + session).utf8)).map { String(format: "%02x", $0) }
            .joined()
        self.root = root
    }

    init?(key: String, root: URL = directory) {
        guard key.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        self.key = key
        self.root = root
    }

    var url: URL { root.appendingPathComponent(key + ".json") }

    private func load() throws -> DesignDocument {
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 12_000_000 else { throw DesignFailure.limit }
            let document = try JSONDecoder().decode(DesignDocument.self, from: data)
            guard document.undo.count + document.redo.count <= 20 else { throw DesignFailure.invalid }
            _ = try DesignScene.decode(JSONEncoder().encode(document.scene))
            return document
        } catch CocoaError.fileReadNoSuchFile {
            return DesignDocument()
        }
    }

    /// Earlier builds addressed documents by the streaming alias. Import a
    /// known alias once when moving a chat to its durable session key.
    func prepare(profile: String, session: String, runtime: String?) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        if let runtime, runtime != session {
            let previous = DesignFile(profile: profile, session: runtime, root: root)
            if FileManager.default.fileExists(atPath: previous.url.path) {
                let document = try previous.load()
                _ = try transact { if $0.revision == 0 { $0 = document } }
                return
            }
            try DesignLegacy.migrate(to: self, profile: profile, session: runtime)
        }
        try DesignLegacy.migrate(to: self, profile: profile, session: session)
    }

    func read() throws -> DesignScene { try load().scene }

    func apply(_ edit: DesignEdit, revision: Int) throws -> DesignScene {
        try transact { try $0.apply(edit.parameters(), at: revision, agent: false) }
    }

    func publish(_ data: Data) throws -> DesignScene {
        struct Batch: Decodable { let revision: Int }
        guard data.count <= 500_000,
            let revision = try? JSONDecoder().decode(Batch.self, from: data).revision,
            let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(fields.keys) == ["revision", "changes"]
        else { throw DesignFailure.invalid }
        return try transact { try $0.apply(fields, at: revision, agent: true) }
    }

    func transact(_ change: (inout DesignDocument) throws -> Void) throws -> DesignScene {
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DesignFailure.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw DesignFailure.unavailable }
        var doc = try load()
        try change(&doc)
        let scene = try DesignScene.decode(JSONEncoder().encode(doc.scene))
        try JSONEncoder().encode(doc).write(to: url, options: .atomic)
        return scene
    }
}
