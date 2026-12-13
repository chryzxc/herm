import Foundation

/// Rebuilds the local Bot overlay without making archive records part of Hermes history.
enum BotTranscriptProjection {
    struct ArchiveRow: Equatable, Sendable {
        let messageID: UUID
        let recordID: String
        let owner: ProfileScopedID
        let position: Date
        let updatedAt: Date
        let recipientSessionID: String?
    }

    static func archived(
        _ message: ChatMessage, from record: BotActivityRecord, position: Date? = nil
    ) -> ChatMessage {
        var message = message
        message.botArchiveRow = ArchiveRow(
            messageID: message.id, recordID: record.id,
            owner: .init(profileID: record.originProfileID, resourceID: record.originSessionID),
            position: position ?? message.timestamp, updatedAt: record.updatedAt,
            recipientSessionID: record.botChatSessionID)
        return message
    }

    private struct BotText: Hashable {
        let bot: String
        let text: String
    }

    private struct Notice: Hashable {
        let bot: String
        let text: String
        let date: Date
    }

    private struct Rows {
        var messages: [ChatMessage] = []
        var byID: [UUID: ChatMessage] = [:]
        var texts = Set<BotText>()
        var notices = Set<Notice>()
        var requests: [String: [ChatMessage]] = [:]

        init(_ base: [ChatMessage]) {
            messages.reserveCapacity(base.count)
            for message in base { append(message) }
        }

        mutating func append(_ message: ChatMessage, from record: BotActivityRecord? = nil) {
            let message = record.map { BotTranscriptProjection.archived(message, from: $0) } ?? message
            messages.append(message)
            if byID[message.id] == nil { byID[message.id] = message }
            guard let bot = message.botProfileID else { return }
            texts.insert(.init(bot: bot, text: message.text))
            if message.role == .user { requests[bot, default: []].append(message) }
            if message.kanbanNotice != nil {
                notices.insert(.init(bot: bot, text: message.text, date: message.timestamp))
            }
        }

        func hasRequest(bot: String, summary: String) -> Bool {
            requests[bot]?.contains { $0.text.hasSuffix(summary) } == true
        }
    }

    /// Preserve archive order among the small number of records eligible to paint the opening tail.
    static func previewRecords(_ records: [BotActivityRecord], limit: Int) -> [BotActivityRecord] {
        let records = records.filter { !$0.isKanbanReference }
        guard records.count > limit else { return records }
        let dates = records.map { max($0.updatedAt, $0.createdAt) }
        return dates.indices.sorted { (dates[$0], $0) > (dates[$1], $1) }
            .prefix(limit).sorted().map { records[$0] }
    }

    static func peerBotReceiptRow(_ record: BotActivityRecord) -> ChatMessage? {
        guard let receipt = record.peerBotReceipt else { return nil }
        return archived(
            ChatMessage(
                id: record.transcriptRowID("peer-request"), role: .user, text: record.summary,
                timestamp: record.createdAt, peerBotReceipt: receipt), from: record)
    }

    static func merge(_ base: [ChatMessage], sessionIDs: Set<String>, records: [BotActivityRecord]) -> [ChatMessage] {
        guard records.contains(where: { !$0.isKanbanReference }) else { return base }
        var rows = Rows(base)
        var seenActivityIDs = Set<String>()
        var peerReceiptIDs: Set<UUID>?
        var repliesByRequest: [UUID: ChatMessage] = [:]
        for record in records where !record.isKanbanReference {
            guard !Task.isCancelled else { return base }
            guard seenActivityIDs.insert(record.id).inserted else { continue }
            if let receipt = Self.peerBotReceiptRow(record) {
                if peerReceiptIDs == nil {
                    peerReceiptIDs = Set(base.lazy.filter { $0.peerBotReceipt != nil }.map(\.id))
                }
                if peerReceiptIDs?.insert(receipt.id).inserted == true { rows.append(receipt) }
                continue
            }
            let result = record.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Sent mentions carry an exact request identity. Older accepted mentions
            // can reconstruct the pair from their recipient session and activity ID.
            let legacyMention =
                record.botChatSessionID != nil && !record.id.hasPrefix("bot-dispatch:")
                && record.summary != "Bot response" && record.linkedCardID == nil
            if let replyID = UUID(uuidString: record.id), record.requestMessageID != nil || legacyMention,
                record.botChatSessionID.map({ !sessionIDs.contains($0) }) ?? true
            {
                let request =
                    record.requestMessageID.flatMap { id in rows.byID[id] }
                    ?? (record.requestMessageID == nil
                        ? rows.requests[record.botID]?.first {
                            $0.timestamp == record.createdAt && $0.text.hasSuffix(record.summary)
                        } : nil)
                let requestID = request?.id ?? record.requestMessageID ?? record.transcriptRowID("request")
                if request == nil {
                    rows.append(
                        ChatMessage(
                            id: requestID, role: .user, text: "@\(record.botName) \(record.summary)",
                            timestamp: record.createdAt, botProfileID: record.botID, botDisplayName: record.botName),
                        from: record)

                }
                if !result.isEmpty, !record.isLive {
                    repliesByRequest[requestID] =
                        rows.byID[replyID]
                        ?? archived(
                            ChatMessage(
                                id: replyID, role: .hermes, text: record.result ?? result, timestamp: record.updatedAt,
                                isError: record.state == .failed || record.state == .canceled,
                                botProfileID: record.botID, botDisplayName: record.botName),
                            from: record, position: request?.timestamp ?? record.createdAt)
                }
                continue
            }
            // The request bubble belongs to this session even while the bot
            // is still working, has no inline reply, or failed.
            if result.isEmpty || record.isLive {
                if record.summary != "Bot response", !record.id.hasPrefix("bot-dispatch:"),
                    !rows.hasRequest(bot: record.botID, summary: record.summary)
                {
                    rows.append(
                        ChatMessage(
                            id: record.transcriptRowID("request"), role: .user,
                            text: "@\(record.botName) \(record.summary)", timestamp: record.createdAt,
                            botProfileID: record.botID, botDisplayName: record.botName), from: record)
                }
                continue
            }
            let alreadyPresent = rows.texts.contains(.init(bot: record.botID, text: result))
            guard !alreadyPresent else { continue }
            // Kanban notices replay as notice cards, not as a bot request.
            if let notices = DockModel.kanbanNotices(from: result) {
                for (index, notice) in notices.enumerated() {
                    guard
                        !rows.notices.contains(.init(bot: record.botID, text: notice.body, date: record.updatedAt))
                    else { continue }
                    rows.append(
                        ChatMessage(
                            id: record.transcriptRowID("notice-\(index)"), role: .hermes, text: notice.body,
                            timestamp: record.updatedAt,
                            botProfileID: record.botID, botDisplayName: record.botName,
                            kanbanNotice: KanbanNotice(text: notice.body)), from: record)
                }
                continue
            }
            // A card's outcome already arrives as a Kanban notice.
            if record.linkedCardID != nil { continue }
            // Another Bot asked, not the user: no request bubble.
            if record.id.hasPrefix("bot-dispatch:") {
                let reply = DockModel.botReply(from: result).reply
                guard !reply.isEmpty,
                    !rows.texts.contains(.init(bot: record.botID, text: reply))
                else { continue }
                rows.append(
                    ChatMessage(
                        id: record.transcriptRowID("reply"), role: .hermes, text: reply,
                        timestamp: record.updatedAt, botProfileID: record.botID,
                        botDisplayName: record.botName, isBotHandoffReply: true), from: record)
                continue
            }
            // "Bot response" marks a bot message nobody asked for (a
            // delivery); show the message without inventing a user bubble.
            if record.summary != "Bot response",
                !rows.hasRequest(bot: record.botID, summary: record.summary)
            {
                rows.append(
                    ChatMessage(
                        id: record.transcriptRowID("request"), role: .user,
                        text: "@\(record.botName) \(record.summary)", timestamp: record.createdAt,
                        botProfileID: record.botID, botDisplayName: record.botName), from: record)
            }
            rows.append(
                ChatMessage(
                    id: record.transcriptRowID("reply"), role: .hermes, text: result, timestamp: record.updatedAt,
                    isError: record.state == .failed || record.state == .canceled,
                    botProfileID: record.botID, botDisplayName: record.botName), from: record)
        }
        // Saved timestamps can tie; stable sorting keeps requests before their replies.
        let pairedIDs = Set(repliesByRequest.values.map(\.id))
        let ordered = rows.messages.filter { !pairedIDs.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
        return ordered.flatMap { message in
            repliesByRequest[message.id].map { [message, $0] } ?? [message]
        }
    }

    /// Reuse the same row constructors after the stored page is brought back into view.
    static func restore(
        _ archived: ArchiveRow, record: BotActivityRecord, sessionIDs: Set<String>
    ) -> ChatMessage? {
        // A late receipt can fill in the recipient after this row was already shown.
        var record = record
        record.botChatSessionID = archived.recipientSessionID
        guard
            var message = merge([], sessionIDs: sessionIDs, records: [record])
                .first(where: { $0.id == archived.messageID })
        else { return nil }
        message.botArchiveRow = archived
        return message
    }

    static func recoveredRecords(
        _ messages: [ChatMessage], known: [BotActivityRecord], origin: String
    ) -> [BotActivityRecord] {
        var existing = Dictionary(grouping: known, by: \.botID)
            .mapValues { Set($0.compactMap(\.result)) }
        var records: [BotActivityRecord] = []
        for (index, message) in messages.enumerated() {
            guard !Task.isCancelled else { return [] }
            guard message.role == .hermes, let botID = message.botProfileID,
                !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                existing[botID]?.contains(message.text) != true
            else { continue }
            let request =
                index > 0 && messages[index - 1].role == .user
                ? messages[index - 1].text
                : "Bot response"
            records.append(
                BotActivityRecord(
                    originSessionID: origin,
                    botID: botID,
                    botName: message.botDisplayName ?? botID,
                    summary: request,
                    state: .completed,
                    createdAt: message.timestamp,
                    updatedAt: message.timestamp,
                    result: message.text
                ))
            existing[botID, default: []].insert(message.text)
        }
        return records
    }
}
