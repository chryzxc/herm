import Foundation

/// A disposable read of the exact child conversation supplied by Hermes.
@MainActor
enum SessionSubagentArchive {
    struct Key: Equatable {
        let owner: String
        let workerID: String
        let sessionID: String
        let profileID: String?
    }

    struct Page {
        let id = UUID()
        let rows: [SessionTraceRow]
        let partial: Bool
        var messages: [(author: String, text: String)] = []
    }

    static func load(_ key: Key, client: HermesRPCClientProtocol) async throws -> Page {
        let limit = 160
        let response = try await HermesControlRPC(client: client).sessionMessages(
            sessionID: key.sessionID, profileID: key.profileID, latest: true,
            limit: limit, includeCompacted: true, inlineImages: false, timeout: 12)
        try Task.checkCancellation()
        guard response["session_id"] == nil || response["session_id"] as? String == key.sessionID,
            response["profile"] == nil || response["profile"] as? String == (key.profileID ?? "default"),
            let raw = response["data"] as? [[String: Any]]
        else { throw HermesGateway.GatewayError.malformedResponse }
        let display = await DockModel.projectStoredRowsOffMain(Array(raw.suffix(limit)), priority: .utility)
        let (restored, _) = await DockModel.parseMessagesOffMain(
            display, defaultBotProfileID: nil, defaultBotDisplayName: nil, priority: .utility)
        try Task.checkCancellation()
        let dates = Dictionary(
            raw.compactMap { row -> (Int, Date)? in
                guard let id = TranscriptHistoryPaging.rowID(row),
                    let stamp = (row["timestamp"] as? NSNumber)?.doubleValue, stamp.isFinite
                else { return nil }
                return (id, Date(timeIntervalSince1970: stamp))
            }, uniquingKeysWith: { first, _ in first })
        let storedIDs = Dictionary(restored.rowIDs.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        let rows = restored.messages.flatMap { message -> [SessionTraceRow] in
            let steps = message.activity.map {
                SessionSubagentJournalProjection.History.tool($0, workerID: key.workerID)
            }
            guard message.role == .hermes, message.hasBodyText, message.systemEvent == nil else { return steps }
            let id = storedIDs[message.id]
            let date = id.flatMap { dates[$0] }
            return steps + [
                SessionTraceRow(
                    id: "child-update:" + (id.map(String.init) ?? message.id.uuidString),
                    parentID: "agent:" + key.workerID, kind: .marker,
                    title: message.isError ? "Worker reported an error" : "Worker update",
                    start: date, end: date, timing: date == nil ? .unavailable : .runtime,
                    outcome: message.isError ? "Error" : "Reported activity", result: message.text)
            ]
        }
        let messages = restored.messages.compactMap { message -> (String, String)? in
            guard message.hasBodyText, message.systemEvent == nil, message.kanbanNotice == nil else { return nil }
            return (message.role == .user ? "Request" : "Worker", DockModel.safeUserDiagnostic(message.text))
        }
        return Page(rows: rows, partial: raw.count >= limit, messages: messages)
    }
}
