import CryptoKit
import Foundation

/// A Dock-owned, session-scoped projection of an explicitly dispatched Bot
/// request. It is deliberately independent of Kanban cards and Bot liveness.
enum BotActivityState: String, CaseIterable, Hashable, Sendable, Codable {
    case queued, working, waiting, completed, failed, canceled

    var label: String { rawValue.capitalized }
}

struct BotActivityRecord: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let originSessionID: String
    var originProfileID: String?
    let botID: String
    let botName: String
    let summary: String
    var state: BotActivityState
    let createdAt: Date
    var updatedAt: Date
    var result: String?
    var linkedCardID: String?
    var botChatSessionID: String?
    var requestMessageID: UUID?
    /// Hermes background process running a Bot DM (`proc_…`); its completion
    /// notice carries the Bot's reply and session.
    var processID: String?
    var peerBotReceipt: PeerBotReceipt?

    init(
        id: String = UUID().uuidString, originSessionID: String, botID: String, botName: String, summary: String,
        state: BotActivityState = .queued, createdAt: Date = Date(), updatedAt: Date = Date(), result: String? = nil,
        linkedCardID: String? = nil, botChatSessionID: String? = nil
    ) {
        self.id = id
        self.originSessionID = originSessionID
        self.botID = botID
        self.botName = botName
        self.summary = summary
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.result = result
        self.linkedCardID = linkedCardID
        self.botChatSessionID = botChatSessionID
    }
}

extension BotActivityRecord {
    /// One stable transcript identity per projected row, across cache, refresh and relaunch.
    func transcriptRowID(_ slot: String) -> UUID {
        let key = "Herm.bot-activity\u{0}\(originSessionID)\u{0}\(id)\u{0}\(slot)"
        return SHA256.hash(data: Data(key.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    /// A durable exact card reference captured from trusted Hermes tool
    /// activity. It is lookup evidence, not a fabricated Bot task row.
    var isKanbanReference: Bool { botID == "kanban-reference" && linkedCardID != nil }
}

private struct BotActivityArchive: Codable {
    let schemaVersion: Int
    let recordsBySessionID: [String: [BotActivityRecord]]

    init(recordsBySessionID: [String: [BotActivityRecord]]) {
        schemaVersion = 1
        self.recordsBySessionID = recordsBySessionID
    }
}

struct BotActivityStore {
    let fileURL: URL
    var sessionDirectory: URL { fileURL.appendingPathExtension("sessions") }

    private struct SessionArchive: Codable {
        let sessionID: String
        let records: [BotActivityRecord]
    }

    init(fileURL: URL? = nil) {
        let supportRoot =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        self.fileURL =
            fileURL
            ?? supportRoot
            .appendingPathComponent("Herm", isDirectory: true)
            .appendingPathComponent("session-bot-activity-v1.json")
    }

    func load() -> [String: [BotActivityRecord]] {
        let decoder = Self.decoder
        var records: [String: [BotActivityRecord]] = [:]
        // Existing v1 archives stay readable. A newer session file supersedes only its own v1 entry.
        if let data = try? Data(contentsOf: fileURL),
            let archive = try? decoder.decode(BotActivityArchive.self, from: data), archive.schemaVersion == 1
        {
            records = archive.recordsBySessionID.filter { !$0.key.isEmpty }
        }
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: sessionDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let session = try? decoder.decode(SessionArchive.self, from: data),
                !session.sessionID.isEmpty,
                file.lastPathComponent == sessionFile(session.sessionID).lastPathComponent
            else { continue }
            records[session.sessionID] = session.records
        }
        return records
    }

    func encoded(_ recordsBySessionID: [String: [BotActivityRecord]]) -> Data? {
        try? Self.encoder.encode(BotActivityArchive(recordsBySessionID: recordsBySessionID))
    }

    fileprivate func saveSession(_ records: [BotActivityRecord], id: String) -> Bool {
        guard !id.isEmpty, let data = try? Self.encoder.encode(SessionArchive(sessionID: id, records: records))
        else { return false }
        return saveEncoded(data, to: sessionFile(id))
    }

    private func sessionFile(_ id: String) -> URL {
        let key = Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return sessionDirectory.appendingPathComponent(key + ".json")
    }

    @discardableResult
    func saveEncoded(_ data: Data) -> Bool {
        saveEncoded(data, to: fileURL)
    }

    private func saveEncoded(_ data: Data, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            print("[Herm] bot activity persistence failed")
            return false
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Mutable archive state stays on the serial queue. Shutdown drains that queue before AppKit exits.
final class BotActivityWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.chryzxc.Herm.bot-activity", qos: .utility)
    private let store: BotActivityStore
    private var pending: [String: [BotActivityRecord]] = [:]
    private var scheduled = false

    init(store: BotActivityStore) { self.store = store }

    func enqueue(_ records: [BotActivityRecord], for sessionID: String) {
        queue.async {
            self.pending[sessionID] = records
            guard !self.scheduled else { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
                self.scheduled = false
                self.commit()
            }
        }
    }

    func flush() {
        queue.sync { commit() }
    }

    private func commit() {
        for (id, records) in pending where store.saveSession(records, id: id) {
            pending.removeValue(forKey: id)
        }
    }
}

/// In-memory offsets into the canonical arrays. Record identity does not change in place.
struct BotActivityIndex {
    struct Location: Equatable {
        let sessionID: String
        let profileID: String?
        let index: Int
    }

    private var locations: [String: [Location]] = [:]
    private(set) var processes: [String: Location] = [:]
    private var liveOffsets: [String: Set<Int>] = [:]
    private(set) var revisions: [String: UInt64] = [:]

    init(_ archive: [String: [BotActivityRecord]] = [:]) {
        for (sessionID, records) in archive {
            for (index, record) in records.enumerated() { append(record, sessionID: sessionID, index: index) }
        }
    }

    mutating func append(_ record: BotActivityRecord, sessionID: String, index: Int) {
        let location = Location(sessionID: sessionID, profileID: record.originProfileID, index: index)
        locations[record.id, default: []].append(location)
        if let process = record.processID { processes[process] = location }
        updateLive(record.isLive, at: location)
    }

    mutating func updateLive(_ isLive: Bool, at location: Location) {
        revisions[location.sessionID, default: 0] &+= 1
        if isLive {
            liveOffsets[location.sessionID, default: []].insert(location.index)
        } else {
            liveOffsets[location.sessionID]?.remove(location.index)
            if liveOffsets[location.sessionID]?.isEmpty == true { liveOffsets[location.sessionID] = nil }
        }
    }

    mutating func replaceProcess(_ process: String?, previous: String?, at location: Location) {
        guard previous != process else { return }
        if let previous, processes[previous] == location { processes.removeValue(forKey: previous) }
        if let process { processes[process] = location }
    }

    func location(for id: String, origin: ProfileScopedID? = nil) -> Location? {
        locations[id]?.first { location in
            guard let origin else { return true }
            return location.sessionID == origin.resourceID && location.profileID == origin.profileID
        }
    }

    func location(for id: String, in sessionID: String) -> Location? {
        locations[id]?.first { $0.sessionID == sessionID }
    }

    func liveRecords(in sessionID: String, rows: [BotActivityRecord]) -> [BotActivityRecord] {
        liveOffsets[sessionID]?.sorted().map { rows[$0] } ?? []
    }
}

enum SessionBotActivityPresentation {
    struct Snapshot: Equatable {
        let list: [BotActivityRecord]
        let kanban: [BotActivityState: [BotActivityRecord]]
        let emptyMessage: String
    }

    static func snapshot(records: [BotActivityRecord], sessionID: String?) -> Snapshot {
        snapshot(records: records, sessionIDs: [sessionID])
    }

    static func snapshot(records: [BotActivityRecord], sessionIDs: [String?]) -> Snapshot {
        let ids = Set(sessionIDs.compactMap { $0 }.filter { !$0.isEmpty })
        let scoped =
            records
            .filter { ids.contains($0.originSessionID) && !$0.isKanbanReference && $0.peerBotReceipt == nil }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id > $1.id
            }
        var columns: [BotActivityState: [BotActivityRecord]] = [:]
        for state in BotActivityState.allCases { columns[state] = scoped.filter { $0.state == state } }
        return Snapshot(list: scoped, kanban: columns, emptyMessage: "No bot work in this session yet.")
    }

    static func state(forKanbanStatus status: String) -> BotActivityState {
        switch status.lowercased() {
        case "ready", "todo", "queued": .queued
        case "running", "claimed", "in_progress": .working
        case "blocked", "review", "waiting": .waiting
        case "done", "completed": .completed
        case "failed", "timed_out", "gave_up": .failed
        case "canceled", "cancelled", "archived": .canceled
        default: .waiting
        }
    }
}
