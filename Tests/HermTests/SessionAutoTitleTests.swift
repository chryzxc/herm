import Foundation
import Testing

@testable import Herm

@Suite struct SessionTitleContextTests {
    @Test(arguments: ["/cpipe", "/cpipe:run", "/CPIPE"])
    func usesTheTaskInsteadOfTheInvocation(command: String) {
        let context = SessionTitleContext(prompt: "\(command) Check release audit logs", reply: "Found two gaps")
        #expect(context.modelInput.contains("Check release audit logs"))
        #expect(!context.modelInput.contains(command))
        #expect(context.isCommandTitle("Run cpipe:run task check"))
        #expect(!context.isCommandTitle("Release audit log review"))
    }

    @Test func commandWithoutATaskCanUseTheRepliesConclusion() {
        let context = SessionTitleContext(
            prompt: "/review",
            reply: "Starting the review. " + String(repeating: "x", count: 2200)
                + " The invite cache serves stale data.")
        #expect(!context.modelInput.contains("User's request"))
        #expect(context.modelInput.contains("Starting the review"))
        #expect(context.modelInput.contains("The invite cache serves stale data."))
        #expect(context.modelInput.count < 1270)
        #expect(!context.isCommandTitle("Invite cache review"))
    }

    @Test func preservesOrdinaryRequestsAndPaths() {
        let context = SessionTitleContext(prompt: "/usr/local/bin has stale scripts", reply: "I found two.")
        #expect(context.command == nil)
        #expect(context.modelInput.contains("/usr/local/bin has stale scripts"))
        #expect(!context.isCommandTitle("Load the skill documentation"))
        #expect(OnDeviceAssist.cleanTitle("NO_TITLE") == nil)
    }
}

@Suite @MainActor struct SessionAutoTitleTests {
    private static let commandTitle = "Run cpipe:run task check"
    private static let topicTitle = "Release audit log review"
    private static let context = SessionTitleContext(
        prompt: "/cpipe Check release audit logs", reply: "Found two gaps.")

    @Test(arguments: [true, false])
    func replacesAnObservedCommandTitleOnlyWhileTheSettingIsEnabled(enabled: Bool) async {
        let rpc = TitleRPC(current: Self.commandTitle)
        let model = makeModel(rpc)
        defer { model.shutdown() }
        observeTitle(in: model)
        await persistTitle(in: model, enabled: enabled)

        #expect(rpc.titleCalls == (enabled ? ["read:live", "write:live"] : []))
        #expect(model.currentSessionTitle == (enabled ? Self.topicTitle : nil))
    }

    @Test func keepsATitleWithNoMatchingAutomaticEvent() async {
        let rpc = TitleRPC(current: Self.commandTitle)
        let model = makeModel(rpc)
        defer { model.shutdown() }
        observeTitle(in: model, runtime: "other-live")
        observeTitle(in: model, storage: "other-stored")
        observeTitle(in: model, profile: "other-profile")
        await persistTitle(in: model)

        #expect(rpc.titleCalls == ["read:live"])
        #expect(model.currentSessionTitle == nil)
    }

    @Test func keepsATitleThatChangedAfterTheAutomaticEvent() async {
        let rpc = TitleRPC(current: "Manual title")
        let model = makeModel(rpc)
        defer { model.shutdown() }
        observeTitle(in: model)
        await persistTitle(in: model)

        #expect(rpc.titleCalls == ["read:live"])
        #expect(model.currentSessionTitle == nil)
    }

    @Test func keepsAMeaningfulAutomaticTitle() async {
        let rpc = TitleRPC(current: Self.topicTitle)
        let model = makeModel(rpc)
        defer { model.shutdown() }
        observeTitle(in: model, title: Self.topicTitle)
        await persistTitle(in: model)

        #expect(rpc.titleCalls == ["read:live"])
    }

    private func makeModel(_ rpc: TitleRPC) -> DockModel {
        let defaults = UserDefaults(suiteName: "Herm.SessionAutoTitleTests.\(UUID())")!
        let model = DockModel(defaults: defaults, loadArchives: false, rpcClient: rpc)
        model.sessionID = "live"
        model.sessionStorageID = "stored"
        model.sessionProfileID = "work"
        return model
    }

    private func observeTitle(
        in model: DockModel, runtime: String = "live", storage: String = "stored", profile: String = "work",
        title: String = commandTitle
    ) {
        model.receiveGatewayEvent(
            "session.title",
            params: [
                "session_id": runtime, "profile": profile,
                "payload": ["session_id": storage, "title": title],
            ])
    }

    private func persistTitle(in model: DockModel, enabled: Bool = true) async {
        await model.persistAutomaticTitle(
            Self.topicTitle, context: Self.context, sessionID: "live", generation: model.sessionResumeGeneration,
            namingEnabled: { enabled })
    }
}

@MainActor private final class TitleRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var titleCalls: [String] = []
    let current: String

    init(current: String) { self.current = current }
    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "session.title", let id = params["session_id"] as? String else { return [:] }
        if let title = params["title"] as? String {
            titleCalls.append("write:\(id)")
            return ["title": title, "pending": false]
        }
        titleCalls.append("read:\(id)")
        return ["title": current]
    }
}
