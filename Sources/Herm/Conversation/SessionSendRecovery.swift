import AppKit
import CryptoKit
import Foundation

/// The outgoing draft is local until Hermes proves delivery. This contains no saved transcript rows.
struct SessionSendRecovery: Sendable {
    struct Record: Codable, Sendable {
        let id: UUID
        let messageID: UUID
        let timestamp: Date
        let text: String
        let displayText: String
        let quote: ReplyQuote?
        var imageURLs: [URL]
        var pdfURLs: [URL]
        var contexts: [ChatContext]
        var imageIDs: [UUID]? = nil
        let mentionProfiles: [String]
        let baselineRowID: Int?
        var submittedText: String?
        var queuedAdmissionID: String?
        var queued: Bool?
        var started: Bool?
        var isQueued: Bool { queued == true && started != true }
        var voiceTurn: Bool?
        var attemptID: UUID

        @MainActor func pending(for owner: SessionComposerDraft.Key) -> SessionPendingSend {
            let images = imageURLs.map { ImageAttachment(image: NSImage(byReferencing: $0), fileURL: $0) }
            let restored =
                imageIDs.map { original in
                    let new = images.map(\.id)
                    return contexts.map { $0.rebindingBrowserImages(from: original, to: new) }
                } ?? contexts
            return SessionPendingSend(
                id: id, owner: owner,
                snapshot: SessionComposerDraft(
                    text: text, images: images, pdfURLs: pdfURLs, contexts: restored, replyQuote: quote,
                    attachmentError: nil, pdfError: nil),
                message: ChatMessage(
                    id: messageID, role: .user, text: displayText, timestamp: timestamp,
                    attachmentURLs: contexts.compactMap(\.attachmentURL) + pdfURLs, restoredImageURLs: imageURLs),
                baselineRowID: baselineRowID, submittedText: submittedText,
                phase: isQueued || started == true ? .acknowledged : .uncertain,
                acceptedStatus: started == true ? "started" : isQueued ? "queued" : nil,
                admissionID: queuedAdmissionID,
                recoveryAttemptID: attemptID)
        }
    }

    let root: URL
    @MainActor static var active = Set<String>()

    static var application: Self {
        Self(
            root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Herm/PendingMessages", isDirectory: true))
    }

    func directory(gatewayID: String, owner: SessionComposerDraft.Key) -> URL? {
        guard let sessionID = owner.sessionID else { return nil }
        let profile = owner.profileID ?? "default"
        let bytes = Data("\(profile.utf8.count):\(profile)\(sessionID)".utf8)
        let scope = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(gatewayID).appendingPathComponent(scope)
    }

    nonisolated static func stage(_ record: Record, in directory: URL) async throws -> Record {
        try await Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var index = 0
            func copy(_ source: URL, maximumBytes: Int? = nil) throws -> URL {
                let access = source.startAccessingSecurityScopedResource()
                defer { if access { source.stopAccessingSecurityScopedResource() } }
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= (maximumBytes ?? Int.max)
                else { throw QuickDraftError.message("An attachment is unavailable or exceeds its size limit.") }
                let folder = directory.appendingPathComponent(String(index))
                index += 1
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                let file = folder.appendingPathComponent(source.lastPathComponent)
                try manager.copyItem(at: source.resolvingSymlinksInPath(), to: file)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                return file
            }
            do {
                var copyRecord = record
                copyRecord.imageURLs = try record.imageURLs.map { try copy($0) }
                copyRecord.pdfURLs = try record.pdfURLs.map { try copy($0, maximumBytes: AttachmentPayload.pdfLimit) }
                for index in copyRecord.contexts.indices {
                    if let url = copyRecord.contexts[index].attachmentURL {
                        copyRecord.contexts[index].attachmentURL = try copy(
                            url, maximumBytes: AttachmentPayload.contextLimit)
                    }
                }
                return copyRecord
            } catch {
                try? manager.removeItem(at: directory)
                throw error
            }
        }.value
    }

    static func save(_ record: Record, in directory: URL) throws {
        let data = try JSONEncoder().encode(record)
        try data.write(to: directory.appendingPathComponent("pending.json"), options: .atomic)
    }

    static func load(from directory: URL) throws -> Record {
        let data = try Data(contentsOf: directory.appendingPathComponent("pending.json"))
        return try JSONDecoder().decode(Record.self, from: data)
    }

    @MainActor func load(gatewayID: String, owner: SessionComposerDraft.Key) throws -> [Record] {
        guard let folder = directory(gatewayID: gatewayID, owner: owner),
            FileManager.default.fileExists(atPath: folder.path)
        else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { UUID(uuidString: $0.lastPathComponent) != nil && !Self.active.contains($0.path) }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pending.json").path) }
            .map { try Self.load(from: $0) }
            .sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
    }

    static func remove(_ directory: URL) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}

extension DockModel {
    var sendRecoveryGatewayID: String {
        HermIntentEntityID.gatewayKey(for: gatewaySettings)
    }

    func sendRecoveryDirectory(for owner: SessionComposerDraft.Key, id: UUID) -> URL? {
        sendRecovery?.directory(gatewayID: sendRecoveryGatewayID, owner: owner)?.appendingPathComponent(id.uuidString)
    }

    func restoreSendRecovery(for owner: SessionComposerDraft.Key) {
        do {
            let records = try sendRecovery?.load(gatewayID: sendRecoveryGatewayID, owner: owner) ?? []
            let loaded = Set(pendingSessionSends.map(\.id))
            let recovered = records.filter { !loaded.contains($0.id) }.map { $0.pending(for: owner) }
            if !recovered.isEmpty { pendingSessionSends.append(contentsOf: recovered) }
        } catch {
            actionErrors.report("Could not restore pending messages", error: error)
        }
    }

    func markSendRecoveryStarted(_ pending: SessionPendingSend) {
        guard let attemptID = pending.recoveryAttemptID,
            let directory = sendRecoveryDirectory(for: pending.owner, id: pending.id)
        else { return }
        do {
            var saved = try SessionSendRecovery.load(from: directory)
            guard saved.attemptID == attemptID else { return }
            saved.started = true
            try SessionSendRecovery.save(saved, in: directory)
        } catch {
            actionErrors.report("Could not save pending message status", error: error)
        }
    }

    func clearSendRecovery(_ pending: SessionPendingSend) {
        guard pending.recoveryAttemptID != nil,
            let directory = sendRecoveryDirectory(for: pending.owner, id: pending.id)
        else { return }
        do {
            // Another window may have explicitly retried this outgoing draft.
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("pending.json").path),
                try SessionSendRecovery.load(from: directory).attemptID == pending.recoveryAttemptID
            else { return }
            try SessionSendRecovery.remove(directory)
        } catch {
            actionErrors.report("Could not clear pending message recovery", error: error)
        }
    }
}
