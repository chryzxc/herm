import SwiftUI

/// Freeze the loaded rows only on explicit request. Defer media and diff projection until visible.
@MainActor
struct ConversationHistoryReview: Identifiable {
    let id = UUID()
    let owner: String
    let frames: [ConversationFrame]

    init(owner: String, messages: [ChatMessage], streamingID: UUID?) {
        self.owner = owner
        frames = messages.compactMap { message in
            guard message.id != streamingID, message.systemEvent == nil, message.kanbanNotice == nil,
                message.hasBodyText || message.hasImages || !message.activity.isEmpty || !message.attachmentURLs.isEmpty
            else { return nil }
            let label = message.role == .user ? "Request" : message.isError ? "Error" : "Reply"
            // Scrubbing redraws adjacent clips repeatedly. Project each frozen row only on first use.
            var projected: ConversationMoment?
            return ConversationFrame(id: message.id, label: label, image: message.images.first) {
                if let projected { return projected }
                let moment = Self.project(message)
                projected = moment
                return moment
            }
        }
    }

    private static func project(_ message: ChatMessage) -> ConversationMoment {
        let calls = message.activity.filter {
            $0.name != ActiveToolCall.thinkingName && $0.name != ActiveToolCall.compactionName
        }
        let safeCalls = calls.filter { $0.outputRisk == nil }
        var files = ConversationChangeSummary.files(in: safeCalls).map(\.path)
        var outputs: [String] = []
        if message.role == .hermes {
            let segments = ChatMediaSegment.prepared(
                messageID: message.id, revision: message.contentRevision, text: message.text, activity: safeCalls)
            outputs = segments.compactMap {
                if case .media(let path) = $0 { return path }
                return nil
            }
            outputs += message.attachmentURLs.map(\.lastPathComponent)
            if !message.images.isEmpty { outputs.append("Images: \(message.images.count)") }
            if let summary = TurnOutcomes(safeCalls).summary { outputs.append(summary) }
        } else {
            files += message.attachmentURLs.map(\.lastPathComponent)
        }
        var seen = Set<String>()
        let author = [message.botDisplayName ?? message.botProfileID].compactMap { $0 }
        let workers = calls.flatMap { [$0.agentID].compactMap { $0 } + ($0.startedSubagentIDs ?? []) }
        let agents = (author + workers).filter { !$0.isEmpty && seen.insert($0).inserted }
        let steps = calls.map { call in
            let reason =
                call.didFail && call.outputRisk == nil
                ? call.resultNote ?? call.evidence?.failureTail.last : nil
            return ConversationMoment.Step(
                name: call.name, outcome: call.isComplete ? call.traceOutcome : nil, agent: call.agentID,
                started: call.startedSubagentIDs ?? [], reason: reason.map { DockModel.safeUserDiagnostic($0) },
                failed: call.didFail)
        }
        return ConversationMoment(
            chat: DockModel.safeUserDiagnostic(GenerativeUIIntegration.readableText(message)),
            agents: agents, files: files.map { DockModel.safeUserDiagnostic($0) }.filter { !$0.isEmpty },
            outputs: outputs.map { DockModel.safeUserDiagnostic($0) }.filter { !$0.isEmpty },
            steps: steps, error: message.isError)
    }
}
