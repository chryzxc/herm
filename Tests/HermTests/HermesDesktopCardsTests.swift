import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct HermesDesktopCardsTests {
    private func connector(_ state: String = "initiated", url: String = "https://example.test/authorize") -> [String:
        Any]
    {
        ["name": "slack", "kind": "connector", "action": "connect", "state": state, "connect_url": url]
    }

    private func snapshot(
        seq: Int = 1, targets: [[String: Any]], settled: Bool? = nil
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "op_id": "operation-a", "seq": seq, "deadline_at": Date.now.addingTimeInterval(300).timeIntervalSince1970,
            "targets": targets,
        ]
        if let settled {
            payload["settled"] = settled
            payload["owner"] = ["type": "session", "session_id": "chat-a"]
        }
        return payload
    }

    @Test func renderCardsAcrossPaneWidthsAndThemes() throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_DESKTOP_CARD_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        _ = DockThemeStore.shared
        let originalTheme = DockThemeRuntime.current
        let originalAppearance = NSApplication.shared.appearance
        defer {
            DockThemeRuntime.current = originalTheme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = originalAppearance
        }
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, initialSessionID: "chat-a", rpcClient: CardRPC())
        model.isHermesConnected = true
        defer { model.shutdown() }

        var slack = connector()
        slack["display"] = "Slack"
        slack["alias"] = "Workspace account"
        let signIn = try #require(
            HermesConnectionOperation.parse(
                snapshot(targets: [slack]), sessionID: "chat-a", previous: nil, isUpdate: false))
        let setup = try #require(
            HermesConnectionOperation.parse(
                snapshot(targets: [
                    [
                        "name": "Calendar and scheduling tools", "kind": "mcp", "state": "pending", "action": "install",
                        "launch": ["kind": "remote", "target": "https://example.test/mcp"],
                        "required_env": [["name": "SERVICE_KEY", "required": true, "secret": true, "default": ""]],
                    ]
                ]), sessionID: "chat-a", previous: nil, isUpdate: false))
        let name = try #require(
            HermesDesktopCardRequest.parse(["request_id": "name", "method": "setup_beat", "beat": "name"]))
        let firstTask = try #require(
            HermesDesktopCardRequest.parse([
                "request_id": "task", "method": "setup_beat", "beat": "build",
                "card": [
                    "options": [
                        ["id": "own", "label": "Bring my own task"],
                        ["id": "plan", "label": "Make a plan for the next release"],
                    ]
                ],
            ]))
        model.approvalText = "git status"
        model.approvalDetails = ApprovalPresentation(
            title: "Run command", detail: "git status", detailIsCommand: true)
        model.status = .needsClarification
        model.clarificationQuestion = "Which list should I check?"
        model.clarificationChoices = ["Personal", "Work"]
        let metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: false)
        let horizontalInset = metrics.contentInset + 4
        for (theme, dark) in [(DockThemeID.clean, false), (.storm, true), (.glass, false), (.mono, true)] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for width in [CGFloat(300), 620] {
                let root = VStack(alignment: .leading, spacing: DockSpacing.group) {
                    ConversationConnectionCard(model: model, operation: signIn)
                    ConversationConnectionCard(model: model, operation: setup)
                    ConversationDesktopRequestCard(model: model, request: name)
                    ConversationDesktopRequestCard(model: model, request: firstTask)
                }
                .dockPadding(DockSpacing.group)
                .frame(width: width, alignment: .leading)
                .background(DockWindowBackground())
                .dockThemedRoot()
                .environment(\.colorScheme, dark ? .dark : .light)
                try writeCardSnapshot(
                    root, width: width, directory: directory, file: "\(theme.rawValue)-\(Int(width)).png")
                if theme == .storm && width == 620 {
                    let comparison = HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ConversationPromptRows(model: model, conversationMetrics: metrics)
                        }
                        .frame(width: width / 2)
                        VStack(spacing: 0) {
                            ConversationConnectionCard(model: model, operation: signIn)
                                .dockPadding(.horizontal, horizontalInset)
                                .dockPadding(.vertical, 8)
                            ConversationDesktopRequestCard(model: model, request: firstTask)
                                .dockPadding(.horizontal, horizontalInset)
                                .dockPadding(.vertical, 8)
                        }
                        .frame(width: width / 2)
                    }
                    .background(DockWindowBackground())
                    .dockThemedRoot()
                    .environment(\.colorScheme, .dark)
                    try writeCardSnapshot(comparison, width: width, directory: directory, file: "comparison.png")
                    let results = (1...2).map { index in
                        ActiveToolCall(
                            id: "connection-\(index)", name: "manage_connections", input: "", context: "",
                            startedAt: .now,
                            result: """
                                {"settled_at": 1800000000, "targets": [
                                  {"name": "example-mcp", "kind": "mcp", "state": "connected"}
                                ]}
                                """,
                            isComplete: true)
                    }
                    let receipts = TurnActivityView(activity: results, runningSince: nil, duration: nil)
                        .dockPadding(DockSpacing.group)
                        .frame(width: width, alignment: .leading)
                        .background(DockWindowBackground())
                        .dockThemedRoot()
                        .environment(\.colorScheme, .dark)
                    try writeCardSnapshot(receipts, width: width, directory: directory, file: "stacked-results.png")
                }
            }
        }
    }

    private func writeCardSnapshot(
        _ root: some View, width: CGFloat, directory: String, file: String
    ) throws {
        let host = NSHostingView(rootView: root)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.width == width)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(file))
    }

    @Test func resumeRestoresSlackCardAndRejectsForeignAndOlderUpdates() throws {
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, initialSessionID: "chat-a",
            rpcClient: CardRPC())
        let pending = snapshot(targets: [connector()])
        model.restoreOpenConversationPrompts(from: ["pending_connection": pending], for: "chat-a")
        #expect(model.sessionAttention["chat-a"]?.status == .needsInput)
        #expect(model.desktopInteractions.connection?.targets.first?.authorizationURL?.host == "example.test")
        #expect(!model.recentEvents.contains { $0.detail.contains("example.test") })

        var foreign = snapshot(seq: 2, targets: [connector("connected")], settled: true)
        foreign["owner"] = ["type": "account"]
        model.receiveGatewayEvent("connection.update", params: ["session_id": "chat-a", "payload": foreign])
        #expect(model.desktopInteractions.connection?.settled == false)

        foreign["owner"] = ["type": "session", "session_id": "chat-b"]
        model.receiveGatewayEvent("connection.update", params: ["session_id": "chat-a", "payload": foreign])
        #expect(model.desktopInteractions.connection?.settled == false)
        model.receiveGatewayEvent(
            "connection.update",
            params: [
                "session_id": "chat-a", "profile": "other-profile",
                "payload": snapshot(
                    seq: 2, targets: [connector("connected")], settled: true),
            ])
        #expect(model.desktopInteractions.connection?.settled == false)

        let settled = snapshot(seq: 2, targets: [connector("connected")], settled: true)
        model.receiveGatewayEvent("connection.update", params: ["session_id": "chat-a", "payload": settled])
        model.receiveGatewayEvent("connection.request", params: ["session_id": "chat-a", "payload": pending])
        #expect(model.desktopInteractions.connection?.settled == true)
        #expect(model.sessionAttention.isEmpty)
        #expect(model.desktopInteractions.connection?.targets.first?.state == "connected")
    }

    @Test func authorizationRejectsInsecureURLsAndCredentials() throws {
        for url in ["file:///tmp/example", "http://example.test", "https://user@example.test", "https:///example"] {
            let request = try #require(
                HermesConnectionOperation.parse(
                    snapshot(targets: [connector(url: url)]), sessionID: "chat-a", previous: nil, isUpdate: false))
            #expect(request.targets.first?.authorizationURL == nil)
        }
    }

    @Test func catalogAndMCPApproveOnlyReviewableActions() throws {
        let rows: [[String: Any]] = [
            [
                "name": "example-plugin", "kind": "plugin", "state": "pending", "action": "install",
                "repo": "https://example.test/plugin", "scan": ["status": "failed", "summary": "Scan failed"],
            ],
            [
                "name": "example-server", "kind": "mcp", "state": "pending", "action": "install",
                "launch": ["kind": "remote", "target": "https://example.test/mcp"],
                "required_env": [["name": "SERVICE_KEY", "required": true, "secret": true, "default": ""]],
            ],
            ["name": "example-skill", "kind": "skill", "state": "pending", "action": "install", "tier": "official"],
        ]
        let operation = try #require(
            HermesConnectionOperation.parse(
                snapshot(targets: rows), sessionID: "chat-a", previous: nil, isUpdate: false))
        #expect(operation.targets[0].canApprove == false)
        #expect(operation.targets[1].canApprove)
        #expect(operation.targets[1].requiredEnv?.first?.name == "SERVICE_KEY")
        #expect(operation.targets[2].canApprove)
    }

    @Test func connectionAnswerIsScopedToTheOperationSessionAndProfile() async throws {
        let rpc = CardRPC()
        let operation = try #require(
            HermesConnectionOperation.parse(
                snapshot(targets: [connector()]), sessionID: "chat-a", previous: nil, isUpdate: false))
        let settled = try await HermesControlRPC(client: rpc).respondToConnection(
            operation, answer: .skip("slack"), profileID: "fixture")
        #expect(settled)
        let request = try #require(rpc.lastRequest)
        #expect(request.method == "connection.respond")
        #expect(request.params["profile"] as? String == "fixture")
        #expect(request.params["op_id"] as? String == "operation-a")
        #expect(request.params["owner"] as? [String: String] == ["type": "session", "session_id": "chat-a"])
        let result = request.params["result"] as? [String: Any]
        #expect(result?["targets"] as? [[String: String]] == [["name": "slack", "status": "skipped"]])
    }

    @Test func historicalConnectionReceiptShowsTheRecordedTimeout() throws {
        let receipt = try #require(
            HermesDesktopCardReceipt.from(
                tool: "manage_connections",
                result: """
                    {"settled_at": 1800000000, "settled_by": "deadline", "targets": [
                      {"name": "slack", "kind": "connector", "state": "expired",
                       "connect_url": "https://example.test/authorize"}
                    ]}
                    """))
        #expect(receipt.title == "Connection setup")
        #expect(receipt.lines == ["Request timed out", "slack · Expired"])
    }

    @Test func unsupportedSetupBeatIsNotAcceptedAsAnAnswerableRequest() {
        #expect(
            HermesGateway.event(forServerRequest: [
                "id": "request-a", "method": "setup_beat",
                "params": ["session_id": "chat-a", "beat": "unknown", "card": [:]],
            ]) == nil)
    }

    @Test func setupCardsKeepServerIdentityAndOfferedChoices() throws {
        let frame: [String: Any] = [
            "id": "request-a", "method": "setup_beat",
            "params": [
                "session_id": "chat-a", "beat": "build",
                "card": ["options": [["id": "own", "label": "Bring my own task"]]],
            ],
        ]
        let event = try #require(HermesGateway.event(forServerRequest: frame))
        #expect(event.type == "desktop.card.request")
        #expect(event.params["session_id"] as? String == "chat-a")
        let payload = try #require(event.params["payload"] as? [String: Any])
        let request = try #require(HermesDesktopCardRequest.parse(payload))
        #expect(request.id == "request-a")
        #expect(request.result(for: .choice("unoffered")) == nil)
        #expect(request.result(for: .choice("own"))?["answer"] as? [String: String] == ["build": "own"])
    }
}

@MainActor
private final class CardRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var lastRequest: (method: String, params: [String: Any])?

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        lastRequest = (method, params)
        return ["status": "ok", "settled": true]
    }
}
