import Foundation
import Testing

@testable import Herm

@MainActor
enum LocalGatewayOwnerConversation {
    static func exercise(_ gateway: HermesGateway, session: String, selectedProfile: String) async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HERM_TEST_OWNER_ROOT"]))
        func viewer() throws -> DockModel {
            let model = DockModel(
                sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
                defaults: try #require(UserDefaults(suiteName: UUID().uuidString)), approvalSoundPlayer: {},
                initialSessionID: session, botActivityFileURL: root.appendingPathComponent("activity.json"),
                loadArchives: false, rpcClient: gateway, refreshesSessionIndexFromEvents: false)
            model.sessionProfileID = "second"
            model.profileScopeID = selectedProfile
            return model
        }
        let original = try viewer()
        gateway.onEvent = { type, params in original.receiveGatewayEvent(type, params: params) }
        defer { gateway.onEvent = nil }
        let admission = try await gateway.request(
            "prompt.submit", params: ["session_id": session, "profile": "second", "text": "Ask the fixture question."])
        _ = try #require(admission["admission_id"] as? String)
        try await wait { original.clarificationRequestID != nil }
        let question = try #require(original.clarificationRequestID)
        gateway.onEvent = nil
        gateway.close()
        try await gateway.connect()
        let recovered = try viewer()
        recovered.replayTrackedGatewayEvents()
        try await wait { recovered.clarificationRequestID == question }
        gateway.onEvent = { type, params in recovered.receiveGatewayEvent(type, params: params) }
        try #require(recovered.respondToClarification("blue"))
        #expect(!recovered.respondToClarification("blue"))
        try await wait { recovered.messages.contains { $0.text.contains("Fixture accepted blue.") } }
        #expect(recovered.messages.filter { $0.text.contains("Fixture accepted blue.") }.count == 1)
        let scope = ["profile": "second", "session_id": session]
        let final = try await gateway.request("session.resume", params: scope)
        #expect((final["open_requests"] as? [[String: Any]])?.isEmpty == true)
        #expect((final["pending"] as? [[String: Any]])?.isEmpty == true)

        _ = try await gateway.request(
            "prompt.submit", params: ["session_id": session, "profile": "second", "text": "Fixture approval check."])
        try await wait { recovered.currentConversationApproval?.approval.detail == "chmod 777" }
        let approval = try #require(recovered.currentConversationApproval)
        try #require(!approval.resolved && approval.approval.choices.contains("deny"))
        let requestID = try #require(approval.approval.requestID)
        gateway.onEvent = nil
        gateway.close()
        try await gateway.connect()
        let reconnected = try viewer()
        gateway.onEvent = { type, params in reconnected.receiveGatewayEvent(type, params: params) }
        reconnected.replayTrackedGatewayEvents()
        try await wait { reconnected.currentConversationApproval?.approval.requestID == requestID }
        let restored = try #require(reconnected.currentConversationApproval)
        try #require(restored.profileID == "second" && !restored.resolved && restored.approval.choices.contains("deny"))
        reconnected.respondToApproval("deny")
        try await wait { reconnected.messages.contains { $0.text.contains("Fixture denial confirmed.") } }
        let settled = try await gateway.request("session.resume", params: scope)
        #expect((settled["prompts"] as? [[String: Any]])?.isEmpty == true)
        #expect((settled["open_requests"] as? [[String: Any]])?.isEmpty == true)

        _ = try await gateway.request(
            "prompt.submit", params: ["session_id": session, "profile": "second", "text": "Fixture DM dispatch."])
        try await wait {
            reconnected.botActivityBySessionID[session]?.contains { $0.processID != nil && $0.isLive } == true
        }
        let dispatch = try #require(reconnected.botActivityBySessionID[session]?.first { $0.processID != nil })
        let handle = try #require(dispatch.processID)
        #expect(dispatch.originProfileID == "second")
        #expect(dispatch.originSessionID == session)
        #expect(handle.hasPrefix("proc_"))
        let other = try await gateway.request("session.create", params: ["profile": "second"])
        let otherSession = try #require(other["session_id"] as? String)
        for (id, profile, origin, process) in [
            ("wrong-profile", "default", session, handle),
            ("wrong-session", "second", otherSession, handle),
            ("missing-handle", "second", session, "proc_unavailable_fixture"),
        ] {
            var record = BotActivityRecord(
                id: "bot-dispatch:\(id)", originSessionID: origin, botID: "default", botName: "default",
                summary: "Scope probe", state: .working, createdAt: Date(), updatedAt: Date())
            record.originProfileID = profile
            record.processID = process
            reconnected.insertBotActivity(record)
        }
        gateway.onEvent = nil
        gateway.close()
        try Data().write(to: root.appendingPathComponent("dm-release"))
        try await wait { FileManager.default.fileExists(atPath: root.appendingPathComponent("dm-done").path) }
        try await gateway.connect()
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while reconnected.botActivityBySessionID[session]?.first(where: { $0.id == dispatch.id })?.isLive == true,
            ContinuousClock.now < deadline
        {
            await reconnected.reconcileBotDispatches()
            try await Task.sleep(for: .milliseconds(100))
        }
        let completed = try #require(reconnected.botActivityBySessionID[session]?.first { $0.id == dispatch.id })
        #expect(completed.state == .completed)
        let revision = reconnected.botActivityRevision
        await reconnected.reconcileBotDispatches()
        #expect(reconnected.botActivityRevision == revision)
        for id in ["wrong-profile", "wrong-session", "missing-handle"] {
            let records = reconnected.botActivityBySessionID.values.flatMap { $0 }
            #expect(records.first { $0.id == "bot-dispatch:\(id)" }?.state == .working)
        }
    }

    private static func wait(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }
}
