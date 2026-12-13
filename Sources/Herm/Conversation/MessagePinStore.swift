import Foundation

/// Herm-owned message bookmarks per profile and conversation. Hermes has no pin
/// feature, so these never touch the runtime. Only references are persisted;
/// message text always comes from Hermes history.
@MainActor
struct MessagePinStore {
    static let didChange = Notification.Name("herm.messagePins.didChange")
    let fileURL: URL
    private typealias Records = [String: [MessagePinRecord]]

    private final class Archive {
        let records: Records
        init(_ records: Records) { self.records = records }
    }

    private struct Read {
        let id = UUID()
        let task: Task<Records?, Never>
    }

    private static let archives: NSCache<NSURL, Archive> = {
        let cache = NSCache<NSURL, Archive>()
        cache.countLimit = 16
        return cache
    }()
    private static var reads: [URL: Read] = [:]

    init(fileURL: URL? = nil) {
        let supportRoot =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        self.fileURL =
            (fileURL
            ?? supportRoot.appendingPathComponent("Herm", isDirectory: true)
            .appendingPathComponent("message-pins-v1.json")).standardizedFileURL
    }

    /// Transcript refreshes can share one cold read without waiting on disk on the UI thread.
    func prepare() async {
        guard Self.archives.object(forKey: fileURL as NSURL) == nil else { return }
        let read: Read
        if let pending = Self.reads[fileURL] {
            read = pending
        } else {
            let url = fileURL
            read = Read(task: Task.detached(priority: .utility) { Self.read(url) })
            Self.reads[fileURL] = read
        }
        let records = await read.task.value
        guard Self.reads[fileURL]?.id == read.id else { return }
        Self.reads.removeValue(forKey: fileURL)
        if let records { Self.cache(records, at: fileURL) }
    }

    func pins(profile: String?, sessionID: String) -> [MessagePinRecord] {
        all()?[scope(profile, sessionID)] ?? []
    }

    /// Reads existing references without loading or retaining any message text.
    func bookmarkedSessions() -> [ProfileScopedID: [MessagePinRecord]] {
        (all() ?? [:]).reduce(into: [:]) { result, entry in
            let key = entry.key.split(separator: "|", maxSplits: 1)
            guard key.count == 2, !entry.value.isEmpty else { return }
            result[ProfileScopedID(profileID: String(key[0]), resourceID: String(key[1]))] = entry.value
        }
    }

    @discardableResult
    func save(_ pins: [MessagePinRecord], profile: String?, sessionID: String) -> Bool {
        guard var stored = all() else {
            DebugLog.write("message pins: archive could not be read")
            return false
        }
        stored[scope(profile, sessionID)] = pins.isEmpty ? nil : pins
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
            Self.cache(stored, at: fileURL)
            NotificationCenter.default.post(name: Self.didChange, object: fileURL)
        } catch {
            DebugLog.write("message pins: persistence failed")
            return false
        }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            DebugLog.write("message pins: file permissions could not be updated")
        }
        return true
    }

    private func all() -> Records? {
        if let archive = Self.archives.object(forKey: fileURL as NSURL) { return archive.records }
        guard let records = Self.read(fileURL) else { return nil }
        Self.cache(records, at: fileURL)
        return records
    }

    private static func cache(_ records: Records, at url: URL) {
        reads.removeValue(forKey: url)
        archives.setObject(Archive(records), forKey: url as NSURL)
    }

    private nonisolated static func read(_ url: URL) -> Records? {
        do {
            return try JSONDecoder().decode(Records.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [:]
        } catch {
            return nil
        }
    }

    private func scope(_ profile: String?, _ sessionID: String) -> String {
        "\(profile ?? "default")|\(sessionID)"
    }
}
