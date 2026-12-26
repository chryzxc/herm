import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// One hosted Group Chat room (`groups.*`). Hermes owns the room log, mention
/// routing, rounds, and member turns; Herm only creates rooms, appends user
/// messages, and replays the log.
struct GroupRoom: Identifiable, Equatable, Sendable {
    struct Member: Equatable, Sendable {
        let memberID: String
        let profile: String
        let handle: String
        let rosterDisplayName: String?
        var displayName: String { rosterDisplayName ?? handle }
        /// A RoomLink member running on another machine's gateway.
        let isRemote: Bool

        init(memberID: String, profile: String, handle: String, displayName: String?, isRemote: Bool = false) {
            self.memberID = memberID
            self.profile = profile
            self.handle = handle
            rosterDisplayName = displayName.flatMap { $0.isEmpty ? nil : $0 }
            self.isRemote = isRemote
        }
    }

    let id: String
    let name: String
    let members: [Member]
    let updatedAt: Date
    var latestSeq = 0
    var revision: Int? = nil

    init(id: String, name: String, members: [Member], updatedAt: Date) {
        self.id = id
        self.name = name
        self.members = members
        self.updatedAt = updatedAt
    }

    init?(_ raw: [String: Any]) {
        guard let id = raw["room_id"] as? String, !id.isEmpty, raw["disbanded_at"] as? Double == nil else { return nil }
        self.id = id
        name = (raw["name"] as? String) ?? id
        members = (raw["members"] as? [[String: Any]] ?? []).compactMap { row in
            guard let profile = row["profile"] as? String else { return nil }
            let handle = (row["handle"] as? String) ?? profile
            let isRemote = (row["target"] as? [String: Any])?["kind"] as? String == "peer"
            return Member(
                memberID: (row["member_id"] as? String) ?? profile, profile: profile, handle: handle,
                displayName: row["display_name"] as? String, isRemote: isRemote)
        }
        updatedAt = Date(timeIntervalSince1970: (raw["updated_at"] as? Double) ?? 0)
        latestSeq = raw["latest_seq"] as? Int ?? 0
        revision = raw["revision"] as? Int
    }

    func member(_ id: String?) -> Member? { members.first { $0.memberID == id } }
}

/// The room-log rows Herm renders. Other event kinds (settle receipts,
/// authority bookkeeping) only advance the cursor.
struct GroupRoomEvent: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case user
        case member(memberID: String)
        case started(memberID: String)
        case failed(memberID: String?)
        case notice
    }

    let id: String
    let seq: Int
    let kind: Kind
    let text: String
    /// Files on a user message (`payload.attachments`).
    var attachments: [GroupRoomAttachment] = []
    let createdAt: Date
    /// nil for room-wide events (rename, stop), which show in every thread.
    let threadID: String?

    init(id: String, seq: Int, kind: Kind, text: String, createdAt: Date = .now, threadID: String? = nil) {
        self.id = id
        self.seq = seq
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.threadID = threadID
    }

    init?(_ raw: [String: Any]) {
        guard let seq = raw["seq"] as? Int, let kindName = raw["kind"] as? String else { return nil }
        let payload = raw["payload"] as? [String: Any] ?? [:]
        let memberID = payload["member_id"] as? String
        id = (raw["event_id"] as? String) ?? "\(seq)"
        self.seq = seq
        createdAt = (raw["created_at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? .now
        threadID = payload["thread_id"] as? String
        switch kindName {
        case "message.user":
            kind = .user
            text = payload["text"] as? String ?? ""
            attachments = (payload["attachments"] as? [[String: Any]] ?? []).compactMap(GroupRoomAttachment.init)
        case "message.member":
            guard let memberID else { return nil }
            kind = .member(memberID: memberID)
            text = payload["text"] as? String ?? ""
        case "turn.started":
            guard let memberID else { return nil }
            kind = .started(memberID: memberID)
            text = ""
        case "turn.failed", "member.unavailable":
            kind = .failed(memberID: memberID)
            text = (payload["error"] as? String) ?? (payload["reason"] as? String) ?? "Member is unavailable."
        case "room.renamed":
            kind = .notice
            text = "Renamed to \(payload["name"] as? String ?? "a new name")"
        case "room.stop_requested":
            kind = .notice
            text = "Stopped"
        default:
            return nil
        }
    }
}

/// A file uploaded with `groups.attachment.upload`; its manifest rides on
/// the next `groups.send` payload.
struct GroupRoomAttachment: Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let name: String
    let mime: String
    let size: Int

    init(id: String, kind: String, name: String, mime: String, size: Int) {
        self.id = id
        self.kind = kind
        self.name = name
        self.mime = mime
        self.size = size
    }

    init?(_ raw: [String: Any]) {
        guard let id = raw["attachment_id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        kind = raw["kind"] as? String ?? "file"
        name = raw["name"] as? String ?? "file"
        mime = raw["mime"] as? String ?? "application/octet-stream"
        size = raw["size"] as? Int ?? 0
    }

    var manifest: [String: Any] { ["attachment_id": id, "kind": kind, "name": name, "mime": mime, "size": size] }

    /// Hermes Agent Desktop's `kindFor`: images, PDFs, everything else.
    static func kind(forMIME mime: String) -> String {
        mime.hasPrefix("image/") ? "image" : mime == "application/pdf" ? "pdf" : "file"
    }
}

/// A command approval a room member is waiting on (`groups.state`
/// `driver_status.pending_actions`, kind `approval`).
struct GroupRoomApproval: Equatable, Sendable {
    let memberID: String
    let taskID: String
    let executionGeneration: Int
    let requestID: String
    let summary: String

    init?(_ raw: [String: Any]) {
        guard raw["kind"] as? String == "approval",
            let memberID = raw["member_id"] as? String,
            let taskID = raw["task_id"] as? String,
            let requestID = raw["request_id"] as? String
        else { return nil }
        self.memberID = memberID
        self.taskID = taskID
        executionGeneration = raw["execution_generation"] as? Int ?? 0
        self.requestID = requestID
        let approval = raw["approval"] as? [String: Any] ?? [:]
        summary =
            (approval["command"] as? String) ?? (approval["description"] as? String) ?? "A command needs approval."
    }
}

/// A retry is valid only for the exact execution attempt offered by Hermes.
struct GroupRoomRetry: Hashable, Sendable {
    let taskID: String
    let memberID: String
    let executionGeneration: Int

    init?(_ raw: [String: Any]) {
        guard raw["kind"] as? String == "retry",
            let taskID = raw["task_id"] as? String, !taskID.isEmpty,
            let memberID = raw["member_id"] as? String, !memberID.isEmpty,
            let generation = raw["execution_generation"] as? Int, generation >= 0
        else { return nil }
        self.taskID = taskID
        self.memberID = memberID
        executionGeneration = generation
    }
}

/// One live room task from `driver_status.member_activity`: the gateway's
/// own record of who is replying, since the room log no longer carries
/// `turn.started` rows.
struct GroupMemberActivity: Hashable, Sendable {
    let memberID: String
    /// `queued`, `running` or `stopping`.
    let status: String
    let threadID: String?
    /// 0-based round of the discussion this task works in.
    var roundIndex: Int?
    var startedAt: Date?
    /// The tool the turn is in now; only the process running it reports this.
    var tool: String?
    /// The turn's last progress frame.
    var progressAt: Date?

    /// The member's turn is executing, not just waiting for admission.
    var isReplying: Bool { status == "running" || status == "stopping" }
    var isQueued: Bool { status == "queued" }

    /// Hermes Desktop's stall rule: a running turn with no frame for two minutes.
    static let stallInterval: TimeInterval = 120

    func isStalled(now: Date) -> Bool {
        guard status == "running", let last = progressAt ?? startedAt else { return false }
        return now.timeIntervalSince(last) >= Self.stallInterval
    }

    init(
        memberID: String, status: String, threadID: String? = nil, roundIndex: Int? = nil, startedAt: Date? = nil,
        tool: String? = nil, progressAt: Date? = nil
    ) {
        self.memberID = memberID
        self.status = status
        self.threadID = threadID
        self.roundIndex = roundIndex
        self.startedAt = startedAt
        self.tool = tool
        self.progressAt = progressAt
    }

    init?(_ raw: [String: Any]) {
        guard let memberID = raw["member_id"] as? String, !memberID.isEmpty,
            let status = raw["status"] as? String, !status.isEmpty
        else { return nil }
        self.memberID = memberID
        self.status = status
        threadID = raw["thread_id"] as? String
        roundIndex = raw["round_index"] as? Int
        startedAt = (raw["started_at"] as? Double).map(Date.init(timeIntervalSince1970:))
        tool = (raw["tool"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        progressAt = (raw["progress_at"] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// nil when the gateway predates `member_activity`, so callers can fall back to the log.
    static func list(from status: [String: Any]?) -> [GroupMemberActivity]? {
        guard let rows = status?["member_activity"] as? [[String: Any]] else { return nil }
        return rows.compactMap(GroupMemberActivity.init)
    }
}

/// Who is replying in one thread right now, in admission order.
enum GroupReplying {
    /// Prefers the gateway's live `member_activity`; older gateways fall back to
    /// `turn.started` rows not yet followed by a reply or failure. `events` must
    /// already be scoped to `thread`.
    static func memberIDs(
        activity: [GroupMemberActivity]?, events: [GroupRoomEvent], thread: String, isWorking: Bool
    ) -> [String] {
        var ids: [String] = []
        if let activity {
            for item in activity where item.isReplying && !ids.contains(item.memberID) {
                if (item.threadID ?? GroupChatStore.mainThreadID) == thread { ids.append(item.memberID) }
            }
            return ids
        }
        guard isWorking else { return [] }
        for event in events {
            switch event.kind {
            case .started(let id): if !ids.contains(id) { ids.append(id) }
            case .member(let id): ids.removeAll { $0 == id }
            case .failed(let id): ids.removeAll { $0 == id }
            default: break
            }
        }
        return ids
    }

    /// "Ada is replying", "Ada and Bo are replying", "Ada, Bo and 2 others are replying".
    static func label(_ names: [String], shown: Int = 2) -> String {
        guard let first = names.first else { return "" }
        if names.count == 1 { return "\(first) is replying" }
        if names.count <= shown + 1 { return "\(ListFormatter.localizedString(byJoining: names)) are replying" }
        let others = names.count - shown
        return "\(names.prefix(shown).joined(separator: ", ")) and \(others) others are replying"
    }
}

/// One member turn as recorded in the member's hidden room session
/// (`Group: <room_id>`, source `bot_room`): the tools it ran and its reply.
/// Hermes doesn't put tool activity in the room log, so this is the only
/// place a client can read it.
struct GroupMemberTurn: Equatable, Sendable {
    var reply: String?
    var tools: [ActiveToolCall] = []

    /// Each user row is the driver's prompt for a new turn.
    static func turns(from rows: [[String: Any]]) -> [GroupMemberTurn] {
        GroupMemberHistory(stored: rows).turns
    }

    /// The room may carry a trimmed copy of the reply, so match on the opening.
    func matches(_ roomText: String) -> Bool {
        guard let reply else { return false }
        return Self.replyPrefix(reply) == Self.replyPrefix(roomText)
    }

    static func replyPrefix(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    /// A prefix can place activity near a trimmed reply, but files and edits need the whole reply to match.
    func matchesDelivery(_ roomText: String) -> Bool {
        reply?.trimmingCharacters(in: .whitespacesAndNewlines)
            == roomText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct GroupMemberHistory: Equatable, Sendable {
    static let limit = 500
    static let tailLimit = 32

    private struct Row: Equatable, Sendable {
        let id: Int?
        let role: String?
        let reply: String?
        let tools: [ActiveToolCall]
    }

    private let rows: [Row]
    private let orderedIDs: [Int]?
    var canRefreshTail: Bool { orderedIDs?.isEmpty == false }

    init(stored: [[String: Any]]) {
        self.init(
            rows: stored.enumerated().map { index, row in
                let id = TranscriptHistoryPaging.rowID(row) ?? TranscriptHistoryPaging.rowID(row, key: "row_id")
                let role = row["role"] as? String
                let tools =
                    role == "assistant"
                    ? DockModel.historyToolCalls(
                        in: row, timestamp: DockModel.dateValue(row["timestamp"]) ?? .distantPast,
                        fallbackIDPrefix: "room-tool:\(id.map { "row-\($0)" } ?? "offset-\(index)")") : []
                let reply = role == "assistant" && tools.isEmpty ? row["content"] as? String : nil
                return Row(id: id, role: role, reply: reply, tools: tools)
            })
    }

    private init(rows: [Row]) {
        self.rows = rows
        let ids = rows.compactMap(\.id)
        orderedIDs = ids.count == rows.count && zip(ids, ids.dropFirst()).allSatisfy { $0 < $1 } ? ids : nil
    }

    func replacingTail(with tail: GroupMemberHistory) -> GroupMemberHistory? {
        guard let orderedIDs, let newest = orderedIDs.last, let incoming = tail.orderedIDs,
            let first = incoming.first, incoming.contains(newest), let start = orderedIDs.firstIndex(of: first)
        else { return nil }
        if rows[start...].elementsEqual(tail.rows) { return self }
        return GroupMemberHistory(rows: Array((rows.prefix(start) + tail.rows).suffix(Self.limit)))
    }

    var turns: [GroupMemberTurn] {
        var turns: [GroupMemberTurn] = []
        for row in rows {
            switch row.role {
            case "user":
                turns.append(GroupMemberTurn())
            case "assistant" where !turns.isEmpty:
                turns[turns.count - 1].tools += row.tools
                if let text = row.reply, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    turns[turns.count - 1].reply = text
                }
            default:
                break
            }
        }
        return turns
    }

    var turnsByReplyPrefix: [String: [GroupMemberTurn]] {
        var indexed: [String: [GroupMemberTurn]] = [:]
        for turn in turns {
            if let reply = turn.reply { indexed[GroupMemberTurn.replyPrefix(reply), default: []].append(turn) }
        }
        return indexed
    }
}

/// RoomLink setup codes, passed between two machines by copy/paste. The home
/// picks the room and member ids first because Hermes scopes the target's
/// grant to them; the target answers with the grant and its catalog.
struct RemoteMemberRequest: Codable, Equatable {
    let roomID: String
    let homeInstallID: String
    let memberID: String
    let handle: String
}

struct RemoteMemberInvite: Codable, Equatable {
    let memberID: String
    let handle: String
    let targetProfile: String
    let displayName: String
    let grant: String
    let endpointURL: String
    /// The target's `catalog` verbatim; `groups.peer.register` compares it exactly.
    let catalogJSON: String

    var catalog: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(catalogJSON.utf8))) as? [String: Any] ?? [:]
    }

    /// The roster row Hermes expects for a peer member.
    var rosterRow: [String: Any] {
        [
            "member_id": memberID, "profile": targetProfile, "handle": handle, "display_name": displayName,
            "target": [
                "kind": "peer", "peer_id": memberID, "profile": targetProfile,
                "installation_id": catalog["installation_id"] as? String ?? "",
                "capability_digest": catalog["catalog_digest"] as? String ?? "",
            ],
        ]
    }
}

enum RoomLinkCode {
    private static let prefix = "herm-roomlink:"

    static func encode<T: Encodable>(_ value: T) -> String {
        prefix + ((try? JSONEncoder().encode(value))?.base64EncodedString() ?? "")
    }

    static func decode<T: Decodable>(_ type: T.Type, from code: String) -> T? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix), let data = Data(base64Encoded: String(trimmed.dropFirst(prefix.count))) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}

struct GroupLastMessage: Equatable {
    let text: String
    let date: Date
    var delivery: GroupOutgoingDelivery = .confirmed
}

/// Ephemeral composer state belongs to the room, not a particular mounted view.
struct GroupComposerDraft {
    var text = ""
    var textRevision = UUID()
    var quote: ReplyQuote?
    var attachments: [GroupRoomAttachment] = []
    var uploadingCount = 0
    var upload: Task<Bool, Never>?
    var uploadID: UUID?
    var submitting = false
}

@MainActor
final class GroupChatStore: ObservableObject {
    /// Hermes' roster rule: 2–6 local profiles per room.
    static let memberLimits = 2...6
    /// v1 uses one thread per room; Hermes requires an explicit thread id.
    nonisolated static let mainThreadID = "main"

    @Published private(set) var isAvailable = false
    @Published private(set) var rooms: [GroupRoom] = []
    @Published private(set) var events: [String: [GroupRoomEvent]] = [:]
    @Published private(set) var pendingRooms: Set<String> = []
    var followUpHistory = ComposerFollowUp.History()
    @Published var composerDrafts: [String: GroupComposerDraft] = [:]
    @Published private(set) var sendingRooms: Set<String> = []
    @Published private(set) var workingRooms: Set<String> = []
    @Published private(set) var roomRunStatus: [String: Bool] = [:]
    @Published private(set) var completedRooms: Set<String> = []
    @Published private(set) var unreadReplyCounts: [String: Int] = [:]
    /// When each room was last seen working; keeps polling fast between chained turns.
    private var lastBusyAt: [String: Date] = [:]
    @Published private(set) var approvals: [String: [GroupRoomApproval]] = [:]
    @Published private(set) var retries: [String: [GroupRoomRetry]] = [:]
    @Published private(set) var blockedRooms: Set<String> = []
    /// Live member tasks per room; absent when the gateway doesn't report them.
    @Published private(set) var memberActivity: [String: [GroupMemberActivity]] = [:]
    /// Running members with no progress frame for `GroupMemberActivity.stallInterval`.
    @Published private(set) var stalledMembers: [String: Set<String>] = [:]
    /// Turn receipts, routing answers and outcomes from the loaded log window.
    @Published private(set) var signals: [String: [GroupRoomSignal]] = [:]
    private var transcripts: [String: GroupRoomTranscript] = [:]
    @Published private(set) var outgoingMessages: [String: [GroupOutgoingMessage]] = [:]
    private var confirmedInFlight: Set<String> = []
    private var inFlightOutgoing: Set<String> = []
    private var canonicalMessages: [String: GroupLastMessage] = [:]
    private var canonicalMessageIDs: [String: String] = [:]
    private var canonicalMessageSeqs: [String: Int] = [:]

    private var roomPreviews = GroupRoomPreviews()

    func transcriptRows(in roomID: String, thread: String) -> [GroupRoomEvent] {
        let rows =
            cursors[roomID] == nil && transcripts[roomID] == nil
            ? roomPreviews.rows(in: roomID, thread: thread)
            : transcript(in: roomID).selection(thread).rows
        let outgoing = (outgoingMessages[roomID] ?? [])
            .filter { ($0.event.threadID ?? Self.mainThreadID) == thread }.map(\.event)
        guard !outgoing.isEmpty else { return rows }
        return (rows + outgoing).sorted { $0.seq < $1.seq }
    }

    func outgoingDelivery(for eventID: String, in roomID: String) -> GroupOutgoingDelivery? {
        outgoingMessages[roomID]?.first { $0.event.id == eventID }?.delivery
    }

    private func publishPreview(_ roomID: String) {
        let local = outgoingMessages[roomID]?.last(where: { !$0.supersededInPreview })?.preview
        let canonical = canonicalMessages[roomID]
        let preview =
            local.flatMap { candidate in
                canonical.map { candidate.date >= $0.date ? candidate : $0 } ?? candidate
            } ?? canonical
        if lastMessages[roomID] != preview { lastMessages[roomID] = preview }
    }

    private func reconcile(_ incoming: [GroupRoomEvent], in roomID: String, retire: Bool) {
        guard var outgoing = outgoingMessages[roomID], !outgoing.isEmpty else { return }
        var matched = Set<String>()
        var newestMatchedIndex: Int?
        for index in outgoing.indices {
            guard incoming.contains(where: { outgoing[index].matches($0) }) else { continue }
            outgoing[index].delivery = .confirmed
            matched.insert(outgoing[index].event.id)
            newestMatchedIndex = index
            if inFlightOutgoing.contains(outgoing[index].event.id) {
                confirmedInFlight.insert(outgoing[index].event.id)
            }
        }
        if let newestMatchedIndex {
            for index in 0...newestMatchedIndex { outgoing[index].supersededInPreview = true }
        }
        if retire { outgoing.removeAll { matched.contains($0.event.id) } }
        outgoingMessages[roomID] = outgoing.isEmpty ? nil : outgoing
        publishPreview(roomID)
    }

    func transcript(in roomID: String) -> GroupRoomTranscript {
        transcripts[roomID] ?? .empty
    }

    private func updateRoomLog(
        _ roomID: String, events additions: [GroupRoomEvent], signals receipts: [GroupRoomSignal],
        prepending: Bool = false, isCurrent: () -> Bool, commitCursor: () -> Void
    ) async -> Bool {
        while !Task.isCancelled, isCurrent() {
            if additions.isEmpty, receipts.isEmpty {
                commitCursor()
                return true
            }
            let previous = transcript(in: roomID)
            let rowCount = previous.events.count + previous.signals.count + additions.count + receipts.count
            let prepared: GroupRoomTranscript
            if rowCount <= 64 {
                // A small room can commit before a pending sidebar refresh starts another log read.
                prepared = previous.merging(events: additions, signals: receipts, prepending: prepending)
            } else {
                let worker = Task.detached(priority: .userInitiated) {
                    previous.merging(events: additions, signals: receipts, prepending: prepending)
                }
                prepared = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
            }
            guard !Task.isCancelled, isCurrent() else { return false }
            // Pagination or the live poll may have advanced the other end of the log.
            guard transcript(in: roomID) === previous else { continue }
            transcripts[roomID] = prepared
            if !additions.isEmpty { events[roomID] = prepared.events }
            if !receipts.isEmpty { signals[roomID] = prepared.signals }
            commitCursor()
            return true
        }
        return false
    }

    func setDraftText(_ text: String, in roomID: String) {
        var draft = composerDrafts[roomID] ?? GroupComposerDraft()
        guard draft.text != text else { return }
        draft.text = text
        draft.textRevision = UUID()
        composerDrafts[roomID] = draft
    }

    /// Chain batches per room. A send captures the exact tail that was pending
    /// at the click, so neither another viewer nor a later paste can reorder it.
    func stageUploads(_ sources: [GroupChatAttachmentUpload.Source], in roomID: String) {
        guard !sources.isEmpty else { return }
        var draft = composerDrafts[roomID] ?? GroupComposerDraft()
        let generation = bindingGeneration
        let previous = draft.upload
        let id = UUID()
        draft.uploadingCount += sources.count
        draft.uploadID = id
        draft.upload = Task {
            var success = await previous?.value ?? true
            for source in sources {
                guard generation == bindingGeneration, !Task.isCancelled else { return false }
                do {
                    let attachment = try await uploadAttachment(source, to: roomID)
                    guard generation == bindingGeneration else { return false }
                    composerDrafts[roomID]?.attachments.append(attachment)
                } catch {
                    guard generation == bindingGeneration else { return false }
                    success = false
                    errorMessage =
                        "Couldn't attach \(source.name): \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
                }
                composerDrafts[roomID]?.uploadingCount -= 1
            }
            if composerDrafts[roomID]?.uploadID == id {
                composerDrafts[roomID]?.upload = nil
            }
            return success
        }
        composerDrafts[roomID] = draft
    }

    @discardableResult
    func submitDraft(in roomID: String, thread: String) -> Task<Void, Never>? {
        guard var draft = composerDrafts[roomID], !draft.submitting,
            !pendingRooms.contains(roomID)
        else { return nil }
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let upload = draft.upload
        let uploadID = draft.uploadID
        let expectedCount = draft.attachments.count + draft.uploadingCount
        let files = draft.attachments
        guard !trimmed.isEmpty || !files.isEmpty || upload != nil else { return nil }
        let quote = draft.quote
        let text = quote?.composing(trimmed) ?? draft.text
        let revision = draft.textRevision
        let generation = bindingGeneration
        draft.submitting = true
        if files.isEmpty && upload == nil {
            draft.text = ""
            draft.quote = nil
        }
        composerDrafts[roomID] = draft
        return Task {
            let ready = await upload?.value ?? true
            guard generation == bindingGeneration else { return }
            defer { if generation == bindingGeneration { composerDrafts[roomID]?.submitting = false } }
            guard ready, !Task.isCancelled else { return }
            var outgoing = files
            if upload != nil {
                guard let current = composerDrafts[roomID], current.uploadID == uploadID,
                    current.textRevision == revision, current.quote == quote,
                    current.attachments.starts(with: files), current.attachments.count == expectedCount
                else { return }
                outgoing = current.attachments
            }
            let files = outgoing
            await send(text, attachments: files, to: roomID, thread: thread) {
                guard !files.isEmpty, var current = self.composerDrafts[roomID] else { return }
                if current.textRevision == revision { current.text = "" }
                if current.quote == quote { current.quote = nil }
                current.attachments.removeAll { files.contains($0) }
                self.composerDrafts[roomID] = current
            }
        }
    }
    @Published private(set) var driverInfo: [String: GroupRoomDriverInfo] = [:]
    /// The gateway advertises `groups.continue`.
    @Published private(set) var supportsContinue = false
    /// A notification asked to open this room at this event; the room view consumes it.
    @Published private(set) var focusRequests: [String: String] = [:]
    /// Room views on screen, counted; replies there don't notify while Herm is active.
    private var viewers: [String: Int] = [:]
    private var viewerPolls: [String: Task<Void, Never>] = [:]
    /// Highest seq per room already shown or announced, so a reply notifies once.
    private var announcedSeq: [String: Int] = [:]
    /// Posts a reply banner; replaced in tests.
    var replyNotifier: (GroupRoom, GroupRoomEvent) -> Void = { GroupReplyNotifier.post(room: $0, event: $1) }
    /// room → member → turns read from the member's hidden session.
    @Published private var memberTurns: [String: [String: [String: [GroupMemberTurn]]]] = [:]
    /// First seq loaded per room; above zero means older history is unloaded.
    @Published private(set) var earliestLoadedSeq: [String: Int] = [:]
    /// Last log seq seen within the current, not yet verified binding.
    @Published private(set) var seenSeq: [String: Int]
    /// Newest message per room for the sidebar row, and the seq it was read at.
    @Published private(set) var lastMessages: [String: GroupLastMessage] = [:]
    private var previewSeq: [String: Int] = [:]
    private var finishedCandidateSeq: [String: Int] = [:]
    private var unreadCountRevision: [String: (seen: Int, latest: Int)] = [:]
    private var roomStateRevision: [String: Int] = [:]
    private var roomStateHead: [String: Int] = [:]
    /// This gateway's install identity and whether RoomLink peers are usable.
    @Published private(set) var installID: String?
    @Published private(set) var isRoomLinkEnabled = false
    @Published private(set) var canHostRoomLink = false
    /// The gateway advertises `groups.attachment.upload`.
    @Published private(set) var supportsAttachments = false
    @Published private(set) var supportsMemberEditing = false
    private(set) var seatableProfiles: Set<String>?
    /// Image previews are owned by the room's visible readers.
    @Published private(set) var attachmentImages: [String: [String: NSImage]] = [:]
    @Published private(set) var localAttachmentURLs: [String: URL] = [:]
    /// Downloads in flight or refused; a refused file stays a named row instead of retrying.
    private var requestedAttachments: [String: [String: UUID]] = [:]
    @Published var errorMessage: String? {
        didSet {
            if let errorMessage { DockActionErrorCenter.shared.report("Group action failed", message: errorMessage) }
        }
    }

    /// Opening a room loads this many log rows; older ones load on demand.
    static let historyWindow = 100
    private var cursors: [String: Int] = [:]
    private var memberSessionIDs: [String: String] = [:]
    private struct MemberHistoryRead {
        let history: GroupMemberHistory
        let fullReadAt: ContinuousClock.Instant
    }
    private var memberHistory: [String: [String: MemberHistoryRead]] = [:]
    private var client: HermesGroupRoomClient?
    private(set) var bindingGeneration = 0
    private var roomRefreshGeneration = 0
    private var roomCapabilityProbe: Task<Bool, Never>?
    private var pollGenerations: [String: Int] = [:]
    private var stoppingRooms: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        seenSeq = [:]
    }

    func isUnread(_ room: GroupRoom) -> Bool { room.latestSeq > (seenSeq[room.id] ?? room.latestSeq) }

    var sidebarInventoryChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany([
            Self.sidebarChanges($rooms),
            Self.sidebarChanges($lastMessages),
            Self.sidebarChanges($isAvailable),
        ])
        .receive(on: RunLoop.main)
        .eraseToAnyPublisher()
    }

    func sidebarRowChanges(_ roomID: String) -> AnyPublisher<Void, Never> {
        Publishers.MergeMany([
            Self.sidebarChanges($workingRooms.map { $0.contains(roomID) }),
            Self.sidebarChanges($roomRunStatus.map { $0[roomID] }),
            Self.sidebarChanges($completedRooms.map { $0.contains(roomID) }),
            Self.sidebarChanges($unreadReplyCounts.map { $0[roomID] }),
            Self.sidebarChanges($pendingRooms.map { $0.contains(roomID) }),
            Self.sidebarChanges($seenSeq.map { $0[roomID] }),
            Self.sidebarChanges($approvals.map { $0[roomID]?.isEmpty != false }),
            Self.sidebarChanges($memberActivity.map { Self.replyingMemberIDs($0[roomID]) }),
        ]).eraseToAnyPublisher()
    }

    func replyingMemberIDs(in roomID: String) -> Set<String> {
        Self.replyingMemberIDs(memberActivity[roomID])
    }

    private static func replyingMemberIDs(_ activity: [GroupMemberActivity]?) -> Set<String> {
        Set((activity ?? []).lazy.filter(\.isReplying).map(\.memberID))
    }

    private static func sidebarChanges<Value: Equatable>(_ publisher: some Publisher<Value, Never>)
        -> AnyPublisher<Void, Never>
    {
        publisher.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    func markSeen(_ roomID: String, through seq: Int) {
        guard seq > (seenSeq[roomID] ?? -1) else { return }
        seenSeq[roomID] = seq
        if unreadReplyCounts[roomID] != nil { unreadReplyCounts[roomID] = nil }
    }

    func bind(to client: HermesRPCClientProtocol) {
        bindingGeneration += 1
        roomCapabilityProbe?.cancel()
        roomCapabilityProbe = nil
        self.client = HermesGroupRoomClient(client)
        seenSeq = [:]
        isAvailable = false
        pendingRooms = []
        sendingRooms = []
        stoppingRooms = []
        errorMessage = nil
        rooms = []
        events = [:]
        transcripts.removeAll()
        roomPreviews = GroupRoomPreviews()
        for draft in composerDrafts.values { draft.upload?.cancel() }
        composerDrafts = [:]
        followUpHistory = .init()
        attachmentImages = [:]
        localAttachmentURLs = [:]
        requestedAttachments = [:]
        cursors = [:]
        pollGenerations = [:]
        previewSeq = [:]
        finishedCandidateSeq = [:]
        unreadCountRevision = [:]
        roomStateRevision = [:]
        roomStateHead = [:]
        lastMessages = [:]
        canonicalMessages = [:]
        canonicalMessageIDs = [:]
        canonicalMessageSeqs = [:]
        outgoingMessages = [:]
        confirmedInFlight = []
        inFlightOutgoing = []
        approvals = [:]
        retries = [:]
        workingRooms = []
        roomRunStatus = [:]
        completedRooms = []
        unreadReplyCounts = [:]
        lastBusyAt = [:]
        blockedRooms = []
        memberActivity = [:]
        stalledMembers = [:]
        signals = [:]
        driverInfo = [:]
        supportsContinue = false
        focusRequests = [:]
        announcedSeq = [:]
        memberTurns = [:]
        memberSessionIDs = [:]
        memberHistory = [:]
        earliestLoadedSeq = [:]
        installID = nil
        isRoomLinkEnabled = false
        canHostRoomLink = false
        supportsAttachments = false
        supportsMemberEditing = false
        seatableProfiles = nil
        let generation = bindingGeneration
        let refresh = roomRefreshGeneration
        Task { [weak self] in
            guard let self, generation == bindingGeneration, refresh == roomRefreshGeneration else { return }
            await refreshRooms()
        }
    }

    /// The sidebar and open rooms share one probe. Room controls can recover even while the sidebar is hidden.
    private func refreshRoomCapabilities() async -> Bool {
        if isAvailable { return true }
        guard let client, !Task.isCancelled else { return false }
        if let roomCapabilityProbe { return await roomCapabilityProbe.value }

        let probe = Task { [weak self] in
            let capabilities = try? await HermesControlRPC(client: client).groupCapabilities()
            guard let self, !Task.isCancelled else { return false }
            roomCapabilityProbe = nil
            guard let capabilities else { return false }

            let driverReady = capabilities["driver"] as? Bool == true
            let methods = capabilities["methods"] as? [String] ?? []
            installID = capabilities["authority_gateway_id"] as? String
            isRoomLinkEnabled = (capabilities["room_link"] as? [String: Any])?["enabled"] as? Bool == true
            canHostRoomLink = driverReady && GroupPeerHosting.canHost(capabilities)
            supportsAttachments = driverReady && methods.contains(HermesFeatureIDs.ID.groupsAttachmentUpload.rawValue)
            seatableProfiles = (capabilities["seatable_profiles"] as? [String]).map { Set($0) }
            supportsMemberEditing = driverReady && methods.contains(HermesFeatureIDs.ID.groupsMembersUpdate.rawValue)
            supportsContinue = driverReady && methods.contains(HermesFeatureIDs.ID.groupsContinue.rawValue)
            isAvailable = driverReady
            return driverReady || methods.contains(HermesFeatureIDs.ID.groupsList.rawValue)
        }
        roomCapabilityProbe = probe
        return await probe.value
    }

    /// A driver can be unavailable while Hermes can still list its existing rooms.
    @discardableResult
    func refreshRooms() async -> Bool {
        guard let client else { return false }
        let generation = bindingGeneration
        roomRefreshGeneration += 1
        let refresh = roomRefreshGeneration
        let foregroundAtStart = roomStateRevision
        guard await refreshRoomCapabilities(),
            generation == bindingGeneration, refresh == roomRefreshGeneration, !Task.isCancelled
        else { return false }
        func invalidInventory() -> Bool {
            if generation == bindingGeneration, refresh == roomRefreshGeneration {
                for roomID in Set(roomRunStatus.keys).union(unreadReplyCounts.keys)
                where foregroundAtStart[roomID] == roomStateRevision[roomID] {
                    if roomRunStatus[roomID] != nil { roomRunStatus[roomID] = nil }
                    if unreadReplyCounts[roomID] != nil { unreadReplyCounts[roomID] = nil }
                    unreadCountRevision[roomID] = nil
                }
            }
            return false
        }
        func current() -> Bool {
            generation == bindingGeneration && refresh == roomRefreshGeneration && !Task.isCancelled
        }
        guard var listed = try? await client.inventory(profile: nil, current: current), current() else {
            return invalidInventory()
        }
        var ids = Set(listed.map(\.id))
        // An empty launch profile is not evidence that the gateway has no rooms.
        // Keep checking the default owner after creating a room on the launch profile.
        if listed.isEmpty || !client.defaultRoomIDs.isEmpty {
            let caps = try? await HermesControlRPC(client: client).groupCapabilities(profileID: "default")
            guard current() else { return false }
            let supportsList =
                caps?["driver"] as? Bool == true
                || (caps?["methods"] as? [String])?.contains(HermesFeatureIDs.ID.groupsList.rawValue) == true
            if supportsList {
                guard let root = try? await client.inventory(profile: "default", current: current), current() else {
                    return invalidInventory()
                }
                let extra = root.filter { ids.insert($0.id).inserted }
                client.defaultRoomIDs = Set(extra.map(\.id))
                listed.append(contentsOf: extra)
            } else if !client.defaultRoomIDs.isEmpty {
                return invalidInventory()
            }
        }
        // A room first seen here starts read; only later activity marks it unread.
        let newRooms = listed.filter { seenSeq[$0.id] == nil && $0.latestSeq >= 0 }
        if !newRooms.isEmpty {
            var seen = seenSeq
            var unread = unreadReplyCounts
            for room in newRooms {
                seen[room.id] = room.latestSeq
                unread[room.id] = nil
            }
            seenSeq = seen
            if unread != unreadReplyCounts { unreadReplyCounts = unread }
        }
        for room in listed {
            if let head = roomStateHead[room.id], head < room.latestSeq {
                if roomRunStatus[room.id] != nil { roomRunStatus[room.id] = nil }
                setRoomCompleted(room.id, false)
            }
            if let cached = unreadCountRevision[room.id], cached.latest < room.latestSeq {
                unreadReplyCounts[room.id] = nil
                unreadCountRevision[room.id] = nil
            }
        }
        roomPreviews.retain(ids)
        if listed != rooms { rooms = listed }
        for room in listed where room.latestSeq != previewSeq[room.id] {
            guard foregroundAtStart[room.id] == roomStateRevision[room.id] else { continue }
            setRoomCompleted(room.id, false)
            finishedCandidateSeq[room.id] = nil
            // The last message sits within the trailing bookkeeping events of its turn.
            let page = try? await client.request(
                HermesFeatureIDs.ID.groupsLog.rawValue,
                params: [
                    "room_id": room.id, "since_seq": max(0, room.latestSeq - 12), "limit": 12,
                ])
            guard generation == bindingGeneration, refresh == roomRefreshGeneration else { return false }
            guard foregroundAtStart[room.id] == roomStateRevision[room.id], let page else { continue }
            if let cursor = page["cursor"] as? Int, page["has_more"] as? Bool == false,
                let rows = page["events"] as? [[String: Any]],
                Self.hasVerifiedFinishedOutcome(rows, cursor: cursor, latest: room.latestSeq)
            {
                finishedCandidateSeq[room.id] = room.latestSeq
            }
            previewSeq[room.id] = room.latestSeq
            let recent = (page["events"] as? [[String: Any]] ?? []).compactMap(GroupRoomEvent.init)
            if viewers[room.id] == nil, page["has_more"] as? Bool == false,
                page["cursor"] as? Int == room.latestSeq
            {
                roomPreviews.remember(recent, in: room.id, fromSidebar: true)
            }
            updateLastMessage(room.id, from: recent)
            reconcile(recent, in: room.id, retire: viewers[room.id] == nil)
            // Rooms on screen announce from their own poll.
            if (viewers[room.id] ?? 0) == 0 { announce(recent, in: room.id) }
        }
        for room in listed {
            guard generation == bindingGeneration, refresh == roomRefreshGeneration else { return false }
            guard foregroundAtStart[room.id] == roomStateRevision[room.id] else { continue }
            await refreshSidebar(
                room, client: client, generation: generation, refresh: refresh,
                stateRevision: foregroundAtStart[room.id])
        }
        return generation == bindingGeneration && refresh == roomRefreshGeneration
    }

    private func refreshSidebar(
        _ room: GroupRoom, client: HermesRPCClientProtocol, generation: Int, refresh: Int, stateRevision: Int?
    ) async {
        let poll = pollGenerations[room.id]
        let state = try? await client.request(HermesFeatureIDs.ID.groupsState.rawValue, params: ["room_id": room.id])
        guard generation == bindingGeneration, refresh == roomRefreshGeneration,
            poll == pollGenerations[room.id], stateRevision == roomStateRevision[room.id]
        else { return }
        let working = (state?["driver_status"] as? [String: Any])?["working"] as? Bool
        guard (state?["room"] as? [String: Any])?["latest_seq"] as? Int == room.latestSeq else {
            setRoomCompleted(room.id, false)
            if roomRunStatus[room.id] != nil { roomRunStatus[room.id] = nil }
            if unreadReplyCounts[room.id] != nil { unreadReplyCounts[room.id] = nil }
            unreadCountRevision[room.id] = nil
            return
        }
        if working == false, finishedCandidateSeq[room.id] == room.latestSeq { setRoomCompleted(room.id, true) }
        roomStateHead[room.id] = room.latestSeq
        recordRoomWorking(working, in: room.id)

        guard let seen = seenSeq[room.id], seen < room.latestSeq else {
            if unreadReplyCounts[room.id] != 0 { unreadReplyCounts[room.id] = 0 }
            return
        }
        if let cached = unreadCountRevision[room.id], cached.seen == seen, cached.latest == room.latestSeq,
            unreadReplyCounts[room.id] != nil
        {
            return
        }
        if unreadReplyCounts[room.id] != nil { unreadReplyCounts[room.id] = nil }
        unreadCountRevision[room.id] = nil
        let countStateRevision = roomStateRevision[room.id]
        var cursor = seen
        var count = 0
        for _ in 0..<20 {
            let page = try? await client.request(
                HermesFeatureIDs.ID.groupsLog.rawValue,
                params: ["room_id": room.id, "since_seq": cursor, "limit": 500])
            guard generation == bindingGeneration, refresh == roomRefreshGeneration,
                seenSeq[room.id] == seen, roomStateRevision[room.id] == countStateRevision
            else { return }
            if let latest = page?["latest_seq"] as? Int, latest != room.latestSeq {
                setRoomCompleted(room.id, false)
                if roomRunStatus[room.id] != nil { roomRunStatus[room.id] = nil }
            }
            guard let rows = page?["events"] as? [[String: Any]],
                let next = page?["cursor"] as? Int, next >= cursor,
                (page?["latest_seq"] as? Int) == room.latestSeq,
                let more = page?["has_more"] as? Bool, !more || next > cursor
            else { return }
            var previous = cursor
            for row in rows {
                guard let seq = row["seq"] as? Int, seq > previous, seq <= next,
                    let kind = row["kind"] as? String
                else { return }
                previous = seq
                if kind == "message.member", seq <= room.latestSeq {
                    guard let event = GroupRoomEvent(row), case .member = event.kind else { return }
                    count += 1
                }
            }
            cursor = next
            if !more || cursor >= room.latestSeq {
                guard cursor >= room.latestSeq else { return }
                unreadReplyCounts[room.id] = count
                unreadCountRevision[room.id] = (seen, room.latestSeq)
                return
            }
        }
    }

    static func hasVerifiedFinishedOutcome(_ rows: [[String: Any]], cursor: Int, latest: Int) -> Bool {
        guard cursor >= latest else { return false }
        let relevant: Set<String> = [
            "message.member", "message.user", "turn.started", "turn.failed", "member.unavailable",
            "room.stop_requested",
        ]
        var previous = 0
        var last: [String: Any]?
        for row in rows {
            guard let seq = row["seq"] as? Int, seq > previous, seq <= latest,
                let kind = row["kind"] as? String
            else { return false }
            previous = seq
            if relevant.contains(kind) { last = row }
        }
        guard let last, let event = GroupRoomEvent(last), case .member = event.kind else { return false }
        return true
    }

    private func setRoomCompleted(_ roomID: String, _ completed: Bool) {
        guard completedRooms.contains(roomID) != completed else { return }
        if completed { completedRooms.insert(roomID) } else { completedRooms.remove(roomID) }
    }

    private func recordRoomWorking(_ working: Bool?, in roomID: String, publishStatus: Bool = true) {
        if working == true { setRoomCompleted(roomID, false) }
        let status = publishStatus ? working : nil
        if roomRunStatus[roomID] != status { roomRunStatus[roomID] = status }
        roomStateRevision[roomID, default: 0] += 1
        guard let working else { return }
        if working { lastBusyAt[roomID] = .now }
        if workingRooms.contains(roomID) != working {
            if working { workingRooms.insert(roomID) } else { workingRooms.remove(roomID) }
        }
    }

    func invalidateConnection() {
        roomRefreshGeneration += 1
        roomCapabilityProbe?.cancel()
        roomCapabilityProbe = nil
        isAvailable = false
        supportsAttachments = false
        supportsMemberEditing = false
        supportsContinue = false
        canHostRoomLink = false
        for roomID in Array(pollGenerations.keys) { pollGenerations[roomID, default: 0] += 1 }
        roomRunStatus = [:]
        completedRooms = []
        unreadReplyCounts = [:]
        unreadCountRevision = [:]
        finishedCandidateSeq = [:]
        previewSeq = [:]
        roomStateHead = [:]
    }

    /// Sidebar preview: "You: …" or "Rook: …" from the newest message event.
    private func updateLastMessage(_ roomID: String, from events: [GroupRoomEvent]) {
        guard
            let event = events.last(where: {
                switch $0.kind {
                case .user, .member: true
                default: false
                }
            })
        else { return }
        var author = "You"
        if case .member(let id) = event.kind {
            author = rooms.first { $0.id == roomID }?.member(id)?.displayName ?? id
        }
        let text = event.text.isEmpty ? (event.attachments.first?.name ?? "") : event.text
        let line = text.drop(while: \.isNewline).prefix(240).prefix { !$0.isNewline }
        let localDate = outgoingMessages[roomID]?.first(where: { $0.matches(event) })?.previewDate
        let previousDate = canonicalMessageIDs[roomID] == event.id ? canonicalMessages[roomID]?.date : nil
        let date = max(event.createdAt, localDate ?? previousDate ?? .distantPast)
        let preview = GroupLastMessage(text: "\(author): \(line)", date: date)
        canonicalMessageIDs[roomID] = event.id
        canonicalMessageSeqs[roomID] = event.seq
        canonicalMessages[roomID] = preview
        publishPreview(roomID)
    }

    static func handle(for profile: String) -> String { profile == "default" ? "hermes" : profile }

    static func members(for bots: [BotSummary]) -> [[String: Any]] {
        bots.map { bot in
            // Hermes addresses the primary profile as @hermes.
            [
                "member_id": bot.id, "profile": bot.id, "handle": handle(for: bot.id),
                "display_name": bot.name,
            ]
        }
    }

    func create(
        name: String, bots: [BotSummary], remote: [RemoteMemberInvite] = [],
        roomID: String = UUID().uuidString.lowercased()
    ) async -> GroupRoomCreationOutcome {
        guard let client, Self.memberLimits.contains(bots.count + remote.count) else { return .notCreated }
        let handles = bots.map { Self.handle(for: $0.id).lowercased() } + remote.map { $0.handle.lowercased() }
        guard Set(handles).count == handles.count else {
            errorMessage = "Each group member needs a unique handle."
            return .notCreated
        }
        let generation = bindingGeneration
        do {
            let result = try await client.request(
                HermesFeatureIDs.ID.groupsCreate.rawValue,
                params: [
                    "room_id": roomID, "name": name, "members": Self.members(for: bots) + remote.map(\.rosterRow),
                ])
            guard generation == bindingGeneration else { return .notCreated }
            guard let room = (result["room"] as? [String: Any]).flatMap(GroupRoom.init), room.id == roomID else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            rooms.removeAll { $0.id == roomID }
            rooms.insert(room, at: 0)
        } catch {
            guard generation == bindingGeneration else { return .notCreated }
            errorMessage =
                "Couldn't create the group: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            return .notCreated
        }
        return await retryRoomSetup(
            GroupRoomSetup(roomID: roomID, name: name, generation: generation, total: remote.count, remaining: remote))
    }

    func canRetryRoomSetup(_ setup: GroupRoomSetup) -> Bool {
        client != nil && setup.generation == bindingGeneration
    }

    func retryRoomSetup(_ setup: GroupRoomSetup) async -> GroupRoomCreationOutcome {
        guard let client, canRetryRoomSetup(setup) else { return .partial(setup) }
        let result = await setup.register(using: client) { setup.generation == self.bindingGeneration }
        guard canRetryRoomSetup(setup) else { return .partial(setup) }
        guard result.remaining.isEmpty else {
            errorMessage = nil
            DockActionErrorCenter.shared.report("Group action failed", message: result.note)
            return .partial(result)
        }
        errorMessage = nil
        return .complete(result.roomID)
    }

    static let maxAttachmentBytes = 15_000_000

    /// Uploads one file to the room; send its manifest with the next message.
    func uploadAttachment(_ url: URL, to roomID: String) async throws -> GroupRoomAttachment {
        guard let client else { throw CocoaError(.featureUnsupported) }
        let generation = bindingGeneration
        let limit = Self.maxAttachmentBytes
        let data = try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try AttachmentPayload.read(url, maximumBytes: limit)
        }.value
        try Task.checkCancellation()
        guard generation == bindingGeneration else { throw CancellationError() }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let attachment = try await GroupChatAttachmentUpload.request(
            data: data, name: url.lastPathComponent, mime: mime, roomID: roomID, client: client,
            isCurrent: { generation == self.bindingGeneration })
        if generation == bindingGeneration { localAttachmentURLs[roomID + ":" + attachment.id] = url }
        return attachment
    }

    func uploadAttachment(_ source: GroupChatAttachmentUpload.Source, to roomID: String) async throws
        -> GroupRoomAttachment
    {
        switch source {
        case .file(let url):
            return try await uploadAttachment(url, to: roomID)
        case .clipboardBitmap(let bitmap):
            let generation = bindingGeneration
            let data = try await Task.detached(priority: .userInitiated) {
                try AttachmentPayload.png(original: nil, bitmap: bitmap)
            }.value
            guard generation == bindingGeneration else { throw CancellationError() }
            return try await uploadAttachment(.clipboardPNG(data), to: roomID)
        case .clipboardPNG(let data):
            guard let client else { throw CocoaError(.featureUnsupported) }
            let generation = bindingGeneration
            return try await GroupChatAttachmentUpload.request(
                data: data, name: source.name, mime: "image/png", roomID: roomID, client: client,
                isCurrent: { generation == self.bindingGeneration })
        }
    }

    func loadImages(_ files: [GroupRoomAttachment], event eventID: String, in roomID: String, generation: Int) async {
        for file in files {
            guard !Task.isCancelled, generation == bindingGeneration else { return }
            await loadImage(file, event: eventID, in: roomID)
        }
    }

    /// Reads one sent image so the bubble can preview it like the main chat. Failure leaves
    /// the file as a named row; the bytes come only from Hermes, never a local copy.
    func loadImage(_ file: GroupRoomAttachment, event eventID: String, in roomID: String) async {
        guard file.kind == "image", let client, requestedAttachments[roomID]?[file.id] == nil else { return }
        let requestID = UUID()
        requestedAttachments[roomID, default: [:]][file.id] = requestID
        let generation = bindingGeneration
        guard
            let result = try? await client.request(
                HermesFeatureIDs.ID.groupsAttachmentDownload.rawValue,
                params: ["room_id": roomID, "attachment_id": file.id, "event_id": eventID]),
            generation == bindingGeneration, requestedAttachments[roomID]?[file.id] == requestID,
            let encoded = result["data_base64"] as? String,
            encoded.utf8.count <= ((Self.maxAttachmentBytes + 2) / 3) * 4
        else { return }
        let data = await Task.detached(priority: .utility) { Data(base64Encoded: encoded) }.value
        guard generation == bindingGeneration, requestedAttachments[roomID]?[file.id] == requestID,
            let data, data.count <= Self.maxAttachmentBytes, let image = NSImage(data: data)
        else { return }
        attachmentImages[roomID, default: [:]][file.id] = image
    }

    @discardableResult
    func send(
        _ text: String, attachments: [GroupRoomAttachment] = [], to roomID: String, thread: String = mainThreadID,
        onAccepted: () -> Void = {}
    ) async -> Bool {
        guard pendingRooms.insert(roomID).inserted else { return false }
        let generation = bindingGeneration
        sendingRooms.insert(roomID)
        defer {
            if generation == bindingGeneration {
                pendingRooms.remove(roomID)
                sendingRooms.remove(roomID)
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return false }
        let id = UUID().uuidString.lowercased()
        // Anchor optimistic rows after the last observed room-log event, without relying on clock sync.
        var event = GroupRoomEvent(id: id, seq: cursors[roomID] ?? 0, kind: .user, text: trimmed, threadID: thread)
        event.attachments = attachments
        let outgoing = GroupOutgoingMessage(
            event: event,
            previewDate: max(.now, lastMessages[roomID]?.date.addingTimeInterval(0.000001) ?? .distantPast))
        outgoingMessages[roomID, default: []].append(outgoing)
        publishPreview(roomID)
        guard let client else {
            if let index = outgoingMessages[roomID]?.firstIndex(where: { $0.event.id == id }) {
                outgoingMessages[roomID]?[index].delivery = .failed
            }
            publishPreview(roomID)
            errorMessage = "Couldn't send: The gateway is unavailable."
            return false
        }
        var payload: [String: Any] = ["text": trimmed, "thread_id": thread]
        if !attachments.isEmpty { payload["attachments"] = attachments.map(\.manifest) }
        inFlightOutgoing.insert(id)
        defer {
            inFlightOutgoing.remove(id)
            confirmedInFlight.remove(id)
        }
        do {
            let result = try await client.request(
                HermesFeatureIDs.ID.groupsSend.rawValue,
                params: ["room_id": roomID, "event_id": id, "payload": payload])
            guard generation == bindingGeneration else { return false }
            let confirmed = outgoing.accepts(result) || confirmedInFlight.contains(id)
            if confirmed, let index = outgoingMessages[roomID]?.firstIndex(where: { $0.event.id == id }) {
                outgoingMessages[roomID]?[index].delivery = .confirmed
                publishPreview(roomID)
            }
            workingRooms.insert(roomID)
            lastBusyAt[roomID] = .now
            errorMessage = nil
            if confirmed { onAccepted() }
            await refreshAfterAction(roomID)
            guard generation == bindingGeneration else { return false }
            if !confirmed, confirmedInFlight.contains(id) { onAccepted() }
            return true
        } catch {
            guard generation == bindingGeneration else { return false }
            let confirmed = confirmedInFlight.contains(id)
            if let index = outgoingMessages[roomID]?.firstIndex(where: { $0.event.id == id }),
                outgoingMessages[roomID]?[index].delivery != .confirmed, !confirmed
            {
                outgoingMessages[roomID]?[index].delivery = .failed
                publishPreview(roomID)
            }
            if confirmed {
                onAccepted()
                return true
            }
            errorMessage = "Couldn't send: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            return false
        }
    }

    /// How long the open room waits before its next poll.
    func pollDelay(_ roomID: String, now: Date = .now) -> Duration {
        Self.pollDelay(working: workingRooms.contains(roomID), lastBusyAt: lastBusyAt[roomID], now: now)
    }

    /// Fast while working and for a grace period after: Hermes queues a reacting
    /// member's turn only once the previous reply lands, so the room briefly reads
    /// idle between turns and a slow idle poll would miss the next one entirely.
    nonisolated static func pollDelay(working: Bool, lastBusyAt: Date?, now: Date) -> Duration {
        if working { return .seconds(1) }
        if let lastBusyAt, now.timeIntervalSince(lastBusyAt) < 20 { return .seconds(1) }
        return .seconds(5)
    }

    private func refreshAfterAction(_ roomID: String) async {
        await poll(roomID, retainsHistory: viewers[roomID] != nil)
    }

    /// Hermes has no room push events. Open rooms replay the log while actions
    /// that finish in a closed room only refresh its sidebar preview and status.
    func poll(_ roomID: String, markRead: Bool = false, retainsHistory: Bool = true) async {
        guard !Task.isCancelled, let client else { return }
        let generation = bindingGeneration
        let pollGeneration = (pollGenerations[roomID] ?? 0) + 1
        pollGenerations[roomID] = pollGeneration
        var appended: [GroupRoomEvent] = []
        var appendedSignals: [GroupRoomSignal] = []
        let initialLoad = cursors[roomID] == nil
        var start = cursors[roomID] ?? 0
        if initialLoad {
            // Long rooms: start near the end instead of replaying every event.
            let latest =
                (try? await client.request(
                    HermesFeatureIDs.ID.groupsLog.rawValue,
                    params: [
                        "room_id": roomID, "since_seq": 0, "limit": 1,
                    ]))?["latest_seq"] as? Int ?? 0
            guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
            start = max(0, latest - (retainsHistory ? Self.historyWindow : 12))
        }
        var cursor = start
        repeat {
            cursor = start
            var pageEvents: [GroupRoomEvent] = []
            var pageSignals: [GroupRoomSignal] = []
            while true {
                guard
                    let page = try? await client.request(
                        HermesFeatureIDs.ID.groupsLog.rawValue,
                        params: [
                            "room_id": roomID, "since_seq": cursor, "limit": 500,
                        ])
                else { return }
                guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
                guard let rows = page["events"] as? [[String: Any]],
                    let next = page["cursor"] as? Int, next >= cursor,
                    let hasMore = page["has_more"] as? Bool, !hasMore || next > cursor
                else { return }
                pageEvents += rows.compactMap(GroupRoomEvent.init)
                if retainsHistory { pageSignals += rows.compactMap(GroupRoomSignal.init) }
                cursor = next
                guard hasMore else { break }
            }
            appended = pageEvents
            appendedSignals = pageSignals
            let hasVisibleEvent = appended.contains { event in
                if case .started = event.kind { return false }
                return true
            }
            guard retainsHistory, initialLoad, !hasVisibleEvent, start > 0 else { break }
            start = max(0, start - Self.historyWindow)
        } while true
        guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
        if retainsHistory {
            let committed = await updateRoomLog(
                roomID, events: appended, signals: appendedSignals,
                isCurrent: { self.bindingGeneration == generation && self.pollGenerations[roomID] == pollGeneration },
                commitCursor: {
                    if initialLoad {
                        self.roomPreviews.remove(roomID)
                        self.earliestLoadedSeq[roomID] = start
                    }
                    self.cursors[roomID] = cursor
                })
            guard committed, generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
        }
        updateLastMessage(roomID, from: appended)
        reconcile(appended, in: roomID, retire: retainsHistory || viewers[roomID] == nil)
        if initialLoad, announcedSeq[roomID] == nil {
            announcedSeq[roomID] = cursor
        } else {
            announce(appended, in: roomID)
        }
        if markRead && !Task.isCancelled { markSeen(roomID, through: cursor) }

        let state = try? await client.request(HermesFeatureIDs.ID.groupsState.rawValue, params: ["room_id": roomID])
        guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
        guard let state else {
            recordRoomWorking(nil, in: roomID)
            return
        }
        let status = state["driver_status"] as? [String: Any]
        guard let working = status?["working"] as? Bool else {
            recordRoomWorking(nil, in: roomID)
            return
        }
        let stateHead = (state["room"] as? [String: Any])?["latest_seq"] as? Int
        let listedHead = rooms.first(where: { $0.id == roomID })?.latestSeq
        if stateHead == nil {
            setRoomCompleted(roomID, false)
            roomStateHead[roomID] = nil
            recordRoomWorking(working, in: roomID, publishStatus: false)
        }
        if let stateHead, listedHead.map({ stateHead >= $0 }) ?? true {
            roomStateHead[roomID] = stateHead
            let completed = !working && stateHead == previewSeq[roomID] && finishedCandidateSeq[roomID] == stateHead
            setRoomCompleted(roomID, completed)
            recordRoomWorking(working, in: roomID)
        }
        let activity = GroupMemberActivity.list(from: status)
        if memberActivity[roomID] != activity { memberActivity[roomID] = activity }
        let now = Date.now
        let stalled = Set((activity ?? []).filter { $0.isStalled(now: now) }.map(\.memberID))
        if stalledMembers[roomID] ?? [] != stalled { stalledMembers[roomID] = stalled }
        let info = GroupRoomDriverInfo(state: state, roomID: roomID)
        if driverInfo[roomID] != info { driverInfo[roomID] = info }
        let actions = status?["pending_actions"] as? [[String: Any]] ?? []
        let pending = actions.compactMap(GroupRoomApproval.init)
        if approvals[roomID] ?? [] != pending { approvals[roomID] = pending }
        let retryActions = actions.compactMap(GroupRoomRetry.init)
        if retries[roomID] ?? [] != retryActions { retries[roomID] = retryActions }
        let blocked = status?["blocked"] as? Bool == true
        if blocked != blockedRooms.contains(roomID) {
            if blocked { blockedRooms.insert(roomID) } else { blockedRooms.remove(roomID) }
        }
        if let room = (state["room"] as? [String: Any]).flatMap(GroupRoom.init),
            let index = rooms.firstIndex(where: { $0.id == roomID }),
            room.latestSeq >= rooms[index].latestSeq, rooms[index] != room
        {
            rooms[index] = room
        }

        guard retainsHistory else { return }
        // Re-read activity for members mid-turn or with a new reply.
        var active = Set(
            appended.compactMap { event -> String? in
                if case .member(let id) = event.kind { return id }
                if case .started(let id) = event.kind { return id }
                return nil
            })
        if working { active.formUnion(transcript(in: roomID).openTurnMembers) }
        if memberTurns[roomID] == nil, let room = rooms.first(where: { $0.id == roomID }) {
            active.formUnion(room.members.map(\.memberID))
        }
        for memberID in active {
            guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
            await refreshActivity(memberID, in: roomID, pollGeneration: pollGeneration)
        }
    }

    private func refreshActivity(_ memberID: String, in roomID: String, pollGeneration: Int) async {
        guard let client, let member = rooms.first(where: { $0.id == roomID })?.member(memberID), !member.isRemote
        else { return }
        let generation = bindingGeneration
        let key = "\(roomID)/\(memberID)"
        if memberSessionIDs[key] == nil {
            let listed = try? await client.request(
                HermesFeatureIDs.ID.sessionList.rawValue,
                params: [
                    "title": "Group: \(roomID)", "profile": member.profile,
                ])
            guard generation == bindingGeneration, pollGenerations[roomID] == pollGeneration else { return }
            let row = (listed?["sessions"] as? [[String: Any]])?.first
            memberSessionIDs[key] = (row?["resolved_id"] as? String) ?? (row?["id"] as? String)
        }
        guard let sessionID = memberSessionIDs[key] else { return }
        let rpc = HermesControlRPC(client: client)
        let previousRead = memberHistory[roomID]?[memberID]
        let previous = previousRead?.history
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == bindingGeneration && pollGenerations[roomID] == pollGeneration
        }
        typealias PreparedHistory = (history: GroupMemberHistory, turns: [String: [GroupMemberTurn]]?)
        func prepare(limit: Int, merging: GroupMemberHistory?) async throws -> PreparedHistory? {
            guard isCurrent() else { throw CancellationError() }
            let page = try await rpc.sessionMessages(
                sessionID: sessionID, profileID: member.profile, latest: true, limit: limit, inlineImages: false)
            guard isCurrent() else { throw CancellationError() }
            guard let rows = page["data"] as? [[String: Any]] else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            let raw = UncheckedTranscriptValue(value: rows)
            return await Task.detached(priority: .utility) {
                let read = GroupMemberHistory(stored: raw.value)
                let history = merging?.replacingTail(with: read) ?? (merging == nil ? read : nil)
                guard let history else { return nil }
                return (history, history == previous ? nil : history.turnsByReplyPrefix)
            }.value
        }
        do {
            var next: PreparedHistory?
            var fullReadAt = previousRead?.fullReadAt ?? .now
            if let previous, previous.canRefreshTail, fullReadAt.duration(to: .now) < .seconds(60) {
                next = try await prepare(limit: GroupMemberHistory.tailLimit, merging: previous)
            }
            if next == nil {
                next = try await prepare(limit: GroupMemberHistory.limit, merging: nil)
                fullReadAt = .now
            }
            guard isCurrent(), let (history, turns) = next else { return }
            memberHistory[roomID, default: [:]][memberID] = MemberHistoryRead(
                history: history, fullReadAt: fullReadAt)
            if let turns, memberTurns[roomID]?[memberID] != turns {
                memberTurns[roomID, default: [:]][memberID] = turns
            }
        } catch {
            // A poll failure leaves the last accepted member activity visible for the next poll.
        }
    }

    /// The stored turn behind a member's posted reply, if its session recorded one.
    func turn(for event: GroupRoomEvent, in roomID: String) -> GroupMemberTurn? {
        guard case .member(let memberID) = event.kind, let turns = memberTurns[roomID]?[memberID] else { return nil }
        guard let matches = turns[GroupMemberTurn.replyPrefix(event.text)] else { return nil }
        return matches.last { $0.matchesDelivery(event.text) } ?? matches.last
    }

    /// The main pane, split panes and pop-outs share one polling lifetime per visible room.
    func watchRoom(_ roomID: String) async {
        guard !Task.isCancelled else { return }
        setViewing(roomID, true)
        let (lifetime, continuation) = AsyncStream<Void>.makeStream()
        defer {
            continuation.finish()
            setViewing(roomID, false)
        }
        if viewerPolls[roomID] == nil {
            viewerPolls[roomID] = Task { [weak self] in
                while !Task.isCancelled {
                    _ = await self?.refreshRoomCapabilities()
                    guard !Task.isCancelled else { return }
                    await self?.poll(roomID, markRead: true)
                    guard let delay = self?.pollDelay(roomID) else { return }
                    try? await Task.sleep(for: delay)
                }
            }
        }
        for await _ in lifetime {}
    }

    /// A room view came on screen or left it.
    func setViewing(_ roomID: String, _ viewing: Bool) {
        let count = viewers[roomID] ?? 0
        if viewing {
            viewers[roomID] = count + 1
        } else if count > 1 {
            viewers[roomID] = count - 1
        } else if count == 1 {
            viewers[roomID] = nil
            if let log = events[roomID] { roomPreviews.remember(log, in: roomID) }
            releaseRoomPresentation(roomID)
        }
    }

    private func releaseRoomPresentation(_ roomID: String) {
        // Invalidate polls that were still preparing this room's history or activity.
        viewerPolls.removeValue(forKey: roomID)?.cancel()
        pollGenerations[roomID, default: 0] += 1
        if events[roomID] != nil { events[roomID] = nil }
        if signals[roomID] != nil { signals[roomID] = nil }
        transcripts[roomID] = nil
        if memberTurns[roomID] != nil { memberTurns[roomID] = nil }
        memberHistory[roomID] = nil
        if earliestLoadedSeq[roomID] != nil { earliestLoadedSeq[roomID] = nil }
        cursors[roomID] = nil
        if attachmentImages[roomID] != nil { attachmentImages[roomID] = nil }
        requestedAttachments[roomID] = nil
    }

    func requestFocus(_ eventID: String, in roomID: String) { focusRequests[roomID] = eventID }

    func consumeFocus(_ roomID: String) -> String? {
        guard let eventID = focusRequests[roomID] else { return nil }
        focusRequests[roomID] = nil
        return eventID
    }

    /// Banners for member replies past the room's announced seq, unless the room
    /// is on screen in an active Herm. The first sighting of a room only records it.
    private func announce(_ newEvents: [GroupRoomEvent], in roomID: String) {
        guard let newest = newEvents.map(\.seq).max() else { return }
        guard let announced = announcedSeq[roomID] else {
            announcedSeq[roomID] = newest
            return
        }
        announcedSeq[roomID] = max(announced, newest)
        let onScreen = (viewers[roomID] ?? 0) > 0 && NSApp?.isActive == true
        guard !onScreen, let room = rooms.first(where: { $0.id == roomID }) else { return }
        for event in newEvents where event.seq > announced {
            if case .member = event.kind, !event.text.isEmpty { replyNotifier(room, event) }
        }
    }

    /// Grants a discussion paused at its round cap one more budget (`groups.continue`).
    func continueDiscussion(_ discussionID: String, in roomID: String) async {
        guard let client, supportsContinue, pendingRooms.insert(roomID).inserted else { return }
        let generation = bindingGeneration
        defer { if generation == bindingGeneration { pendingRooms.remove(roomID) } }
        do {
            _ = try await client.request(
                HermesFeatureIDs.ID.groupsContinue.rawValue,
                params: ["room_id": roomID, "discussion_event_id": discussionID])
            guard generation == bindingGeneration else { return }
            workingRooms.insert(roomID)
            lastBusyAt[roomID] = .now
            await refreshAfterAction(roomID)
        } catch {
            guard generation == bindingGeneration else { return }
            errorMessage = "Couldn't continue: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
    }

    /// Prepends the window of log rows before the earliest loaded one.
    func loadEarlier(_ roomID: String) async {
        guard let client, let end = earliestLoadedSeq[roomID], end > 0 else { return }
        let generation = bindingGeneration
        let start = max(0, end - Self.historyWindow)
        var older: [GroupRoomEvent] = []
        var olderSignals: [GroupRoomSignal] = []
        var cursor = start
        while cursor < end {
            guard
                let page = try? await client.request(
                    HermesFeatureIDs.ID.groupsLog.rawValue,
                    params: [
                        "room_id": roomID, "since_seq": cursor, "limit": min(500, end - cursor),
                    ])
            else { return }
            guard generation == bindingGeneration, earliestLoadedSeq[roomID] == end else { return }
            guard let rows = page["events"] as? [[String: Any]],
                let next = page["cursor"] as? Int, next >= cursor,
                let hasMore = page["has_more"] as? Bool, !hasMore || next > cursor
            else { return }
            older += rows.compactMap(GroupRoomEvent.init).filter { $0.seq <= end }
            olderSignals += rows.compactMap(GroupRoomSignal.init).filter { $0.seq <= end }
            cursor = next
            guard hasMore else { break }
        }
        let committed = await updateRoomLog(
            roomID, events: older, signals: olderSignals, prepending: true,
            isCurrent: { self.bindingGeneration == generation && self.earliestLoadedSeq[roomID] == end },
            commitCursor: { self.earliestLoadedSeq[roomID] = start })
        guard committed else { return }
        if older.contains(where: { event in
            outgoingMessages[roomID]?.contains(where: { $0.matches(event) }) == true
        }) {
            let currentSeq = canonicalMessageSeqs[roomID] ?? -1
            updateLastMessage(roomID, from: older.filter { $0.seq > currentSeq })
        }
        reconcile(older, in: roomID, retire: true)
    }

    func groupCapabilities(profileID: String? = nil) async throws -> [String: Any] {
        guard let client else { throw GroupPeerHosting.connectionChanged }
        let generation = bindingGeneration
        let caps = try await HermesControlRPC(client: client).groupCapabilities(profileID: profileID)
        guard bindingGeneration == generation else { throw GroupPeerHosting.connectionChanged }
        try Task.checkCancellation()
        return caps
    }

    func peerInvite(_ request: RemoteMemberRequest, bot: BotSummary, supportsRenewal: Bool = false) async throws
        -> RemoteMemberInvite
    {
        guard let client else { throw GroupPeerHosting.connectionChanged }
        let generation = bindingGeneration
        let result = try await HermesControlRPC(client: client).groupPeerInvite(
            request, profileID: bot.id, supportsRenewal: supportsRenewal)
        guard bindingGeneration == generation else { throw GroupPeerHosting.connectionChanged }
        try Task.checkCancellation()
        let endpoint = result["endpoint"] as? [String: Any]
        guard endpoint?["available"] as? Bool == true, let url = endpoint?["url"] as? String, !url.isEmpty,
            let grant = result["grant"] as? String, !grant.isEmpty, let catalog = result["catalog"] as? [String: Any],
            result["target_profile"] as? String == bot.id,
            let catalogData = try? JSONSerialization.data(withJSONObject: catalog)
        else {
            throw GatewayConnectionError.unavailable("Hermes did not return a valid RoomLink invite for this bot.")
        }
        return RemoteMemberInvite(
            memberID: request.memberID, handle: request.handle, targetProfile: bot.id, displayName: bot.name,
            grant: grant, endpointURL: url, catalogJSON: String(decoding: catalogData, as: UTF8.self))
    }

    /// Target side: answer a manually shared request with a RoomLink invite code.
    func invite(_ request: RemoteMemberRequest, bot: BotSummary) async -> String? {
        let generation = bindingGeneration
        do {
            let invite = try await peerInvite(request, bot: bot)
            errorMessage = nil
            return RoomLinkCode.encode(invite)
        } catch {
            guard generation == bindingGeneration else { return nil }
            errorMessage =
                "Couldn't create the invite: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            return nil
        }
    }

    func retry(_ action: GroupRoomRetry, in roomID: String) async {
        guard let client, retries[roomID]?.contains(action) == true, pendingRooms.insert(roomID).inserted else {
            return
        }
        let generation = bindingGeneration
        defer { if generation == bindingGeneration { pendingRooms.remove(roomID) } }
        do {
            _ = try await client.request(
                HermesFeatureIDs.ID.groupsRetry.rawValue,
                params: [
                    "room_id": roomID, "task_id": action.taskID, "member_id": action.memberID,
                    "execution_generation": action.executionGeneration,
                ])
            guard generation == bindingGeneration else { return }
            errorMessage = nil
        } catch {
            guard generation == bindingGeneration else { return }
            errorMessage = "Couldn't retry: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
        await refreshAfterAction(roomID)
    }

    func stop(_ roomID: String) async {
        guard let client, stoppingRooms.insert(roomID).inserted else { return }
        let generation = bindingGeneration
        defer {
            if generation == bindingGeneration { stoppingRooms.remove(roomID) }
        }
        do {
            _ = try await client.request(HermesFeatureIDs.ID.groupsStop.rawValue, params: ["room_id": roomID])
            guard generation == bindingGeneration else { return }
            errorMessage = nil
        } catch {
            guard generation == bindingGeneration else { return }
            errorMessage =
                "Could not stop the group: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
        await refreshAfterAction(roomID)
    }

    func updateMembers(
        of room: GroupRoom, selected: Set<String>, bots: [BotSummary]
    ) async -> GroupRoom? {
        guard let client, supportsMemberEditing, let revision = room.revision,
            !room.members.contains(where: \.isRemote), Self.memberLimits.contains(selected.count),
            !workingRooms.contains(room.id), !pendingRooms.contains(room.id)
        else {
            errorMessage = "Group members can only be changed when the room is idle and its gateway supports editing."
            return nil
        }
        let retained = room.members.filter { selected.contains($0.profile) }
        let existing = Set(retained.map(\.profile))
        let added = bots.filter {
            selected.contains($0.id) && !existing.contains($0.id) && (seatableProfiles?.contains($0.id) ?? true)
        }.map {
            GroupRoom.Member(memberID: $0.id, profile: $0.id, handle: Self.handle(for: $0.id), displayName: $0.name)
        }
        let members = retained + added
        guard members.count == selected.count else {
            errorMessage = "One or more selected bots are unavailable on this gateway."
            return nil
        }

        let generation = bindingGeneration
        pendingRooms.insert(room.id)
        defer { if generation == bindingGeneration { pendingRooms.remove(room.id) } }
        do {
            let edited = try await HermesControlRPC(client: client).updateGroupMembers(
                roomID: room.id, revision: revision, members: members)
            guard generation == bindingGeneration else { return nil }
            // A room list read begun before the write may still contain the old roster.
            roomRefreshGeneration += 1
            if let index = rooms.firstIndex(where: { $0.id == room.id }), rooms[index].latestSeq <= edited.latestSeq {
                rooms[index] = edited
            }
            errorMessage = nil
            return edited
        } catch {
            guard generation == bindingGeneration else { return nil }
            errorMessage =
                "Could not edit group members: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            return nil
        }
    }

    @discardableResult
    func rename(_ roomID: String, to name: String) async -> Bool {
        guard let client, pendingRooms.insert(roomID).inserted else { return false }
        let generation = bindingGeneration
        defer { if generation == bindingGeneration { pendingRooms.remove(roomID) } }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            _ = try await client.request(
                HermesFeatureIDs.ID.groupsRename.rawValue,
                params: ["room_id": roomID, "event_id": UUID().uuidString.lowercased(), "name": trimmed])
            guard generation == bindingGeneration else { return false }
            errorMessage = nil
        } catch {
            guard generation == bindingGeneration else { return false }
            errorMessage =
                "Could not rename the group: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            return false
        }
        await refreshRooms()
        return generation == bindingGeneration
    }

    func disband(_ roomID: String) async {
        guard let client, pendingRooms.insert(roomID).inserted else { return }
        let generation = bindingGeneration
        defer { if generation == bindingGeneration { pendingRooms.remove(roomID) } }
        do {
            let result = try await client.request(
                HermesFeatureIDs.ID.groupsDisband.rawValue, params: ["room_id": roomID])
            guard generation == bindingGeneration else { return }
            guard let tombstone = result["tombstone"] as? [String: Any],
                tombstone["room_id"] as? String == roomID,
                let disbandedAt = tombstone["disbanded_at"] as? Double, disbandedAt.isFinite
            else {
                errorMessage = "Hermes did not confirm that the group was disbanded. Refresh before retrying."
                return
            }
            let refreshed = await refreshRooms()
            guard generation == bindingGeneration else { return }
            if !refreshed || rooms.contains(where: { $0.id == roomID }) {
                errorMessage = "Hermes reported disbanding the group, but its removal could not be verified."
            } else {
                releaseRoomPresentation(roomID)
                roomPreviews.remove(roomID)
                outgoingMessages[roomID] = nil
                canonicalMessages[roomID] = nil
                canonicalMessageIDs[roomID] = nil
                canonicalMessageSeqs[roomID] = nil
                lastMessages[roomID] = nil
                errorMessage = nil
            }
        } catch {
            guard generation == bindingGeneration else { return }
            errorMessage =
                "Couldn't disband the group: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
    }

    /// Room members may only offer `once` or `deny` (Hermes' room driver).
    func respond(to approval: GroupRoomApproval, in roomID: String, approve: Bool) async {
        guard let client, pendingRooms.insert(roomID).inserted else { return }
        let generation = bindingGeneration
        defer { if generation == bindingGeneration { pendingRooms.remove(roomID) } }
        do {
            _ = try await client.request(
                HermesFeatureIDs.ID.groupsApprove.rawValue,
                params: [
                    "room_id": roomID, "member_id": approval.memberID, "task_id": approval.taskID,
                    "execution_generation": approval.executionGeneration, "request_id": approval.requestID,
                    "choice": approve ? "once" : "deny",
                ])
            guard generation == bindingGeneration else { return }
            errorMessage = nil
        } catch {
            guard generation == bindingGeneration else { return }
            errorMessage =
                "Could not answer group approval: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
        await refreshAfterAction(roomID)
    }
}
