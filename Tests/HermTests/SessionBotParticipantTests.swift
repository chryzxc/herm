import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionBotParticipantTests {
    @Test func attributedRepliesAndCallsShareOneParticipantWithoutGuessingMentions() {
        let request = ChatMessage(role: .user, text: "Ask Ember and Lumen")
        let reply = ChatMessage(role: .hermes, text: "Review", botProfileID: "lumen", botDisplayName: "Lumen")
        let second = ChatMessage(role: .hermes, text: "Done", botProfileID: "lumen", botDisplayName: "Lumen")
        let direct = BotActivityRecord(
            id: "job", originSessionID: "session", botID: "ember", botName: "Ember", summary: "Check")
        let bots = SessionBotParticipants.collect(messages: [request, reply, second], records: [direct, direct])
        #expect(bots.map(\.id) == ["lumen", "ember"])
        #expect(bots[0].messageIDs == [reply.id, second.id])
        #expect(bots[0].requestIDs == [request.id.uuidString])
        #expect(bots[1].dispatchIDs == ["job"])
        #expect(SessionBotParticipants.collect(messages: [request]).isEmpty)
    }

    @Test func chatAttributionAndSessionLookupAgree() {
        let message = ChatMessage(role: .hermes, text: "Reply")
        #expect(SessionBotParticipants.authorID(message, activeProfileID: "ember") == "ember")
        #expect(SessionBotParticipants.collect(messages: [message], activeProfileID: "ember").first?.id == "ember")
        #expect(
            SessionBotParticipants.authorID(ChatMessage(role: .user, text: "hello"), activeProfileID: "ember") == nil)
    }

    @Test func timelineIncludesTranscriptBotsAcrossRequestsAndKeepsDelegatesSeparate() {
        let model = DockModel(initialSessionID: "participants-fixture")
        model.messages = [
            ChatMessage(role: .user, text: "Review"),
            ChatMessage(role: .hermes, text: "Checked", botProfileID: "ember", botDisplayName: "Ember"),
            ChatMessage(role: .user, text: "Check again"),
            ChatMessage(role: .hermes, text: "Approved", botProfileID: "lumen", botDisplayName: "Lumen"),
            ChatMessage(role: .hermes, text: "Also checked", botProfileID: "ember", botDisplayName: "Ember"),
        ]
        let trace = SessionTraceModel()
        trace.update(model)
        let rows = trace.turns.flatMap(\.rows)
        let bots = SessionActivityLanes(SessionCrewProjection(rows: rows)).lanes.filter { $0.kind != .main }
        #expect(bots.map(\.kind) == [.bot, .bot])
        #expect(Set(bots.map(\.identity)) == ["ember", "lumen"])
        #expect(bots.flatMap(\.actors).allSatisfy { $0.row.timing == .unavailable })
        #expect(trace.turns.last?.rows.contains { $0.crewProfileID == "lumen" } == true)
    }

    @Test func subagentLanesExcludeConfiguredBots() {
        let rows = [
            SessionTraceRow(id: "worker", kind: .agent, title: "Worker", timing: .unavailable, active: true),
            SessionTraceRow(
                id: "failure", kind: .agent, title: "Failed worker", timing: .unavailable, outcome: "Failed"),
            SessionTraceRow(
                id: "bot", kind: .agent, title: "Bot", timing: .unavailable, active: true, crewProfileID: "ember"),
        ]
        let lanes = SessionActivityLanes(SessionCrewProjection(rows: rows)).lanes
        #expect(lanes.filter { $0.kind == .subagent }.map(\.id) == ["worker", "failure"])
        #expect(lanes.filter { $0.kind == .bot }.map(\.identity) == ["ember"])
    }
}
