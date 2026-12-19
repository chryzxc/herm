import Foundation

/// Compatibility with legacy quota keys. New credentials belong to Hermes.
struct ProviderKeyStore: Sendable, Equatable {
    private static let mutations = NSLock()
    let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL
    }

    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/herm/providers.json")
    }

    /// The trimmed stored key for a catalog entry, or nil when absent or blank.
    func savedKey(_ storageKey: String) -> String? {
        guard let entries = try? loadEntries(),
            let entry = entries[storageKey] as? [String: Any],
            let key = (entry["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !key.isEmpty
        else { return nil }
        return key
    }

    func contains(_ storageKey: String) -> Bool {
        savedKey(storageKey) != nil
    }

    func presentKeys() async throws -> Set<String> {
        try await Task.detached(priority: .utility) {
            let entries = try loadEntries()
            return Set(
                entries.compactMap { name, value -> String? in
                    guard let key = (value as? [String: Any])?["key"] as? String,
                        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { return nil }
                    return name
                })
        }.value
    }

    func save(_ key: String?, storageKey: String) throws {
        try Self.mutations.withLock {
            var entries = try loadEntries()
            if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                entries[storageKey] = ["key": key]
            } else if entries.removeValue(forKey: storageKey) == nil {
                return
            }
            let directory = fileURL.deletingLastPathComponent()
            let manager = FileManager.default
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
            let temporary = directory.appendingPathComponent(UUID().uuidString)
            guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            defer { try? manager.removeItem(at: temporary) }
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(temporary.path, fileURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func loadEntries() throws -> [String: Any] {
        var info = stat()
        if lstat(fileURL.path, &info) != 0 {
            if errno == ENOENT { return [:] }
            throw CocoaError(.fileReadUnknown)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG,
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }
        return json
    }
}
