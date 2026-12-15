import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SessionTraceRenderTests {
    @Test func renderSubagentJournal() async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_TRACE_UI_DIR"] else { return }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let theme = DockThemeRuntime.current
        defer {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
        }
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: "journal-fixture-\(UUID())")!, initialSessionID: "fixture",
            botActivityFileURL: root.appendingPathComponent("bots.json"), rpcClient: MessagePinRPCClient())
        let bots = BotModeModel(publishesGlobalMentions: false)
        bots.bind(to: SubagentRosterFixtureRPC(), capabilityAvailable: true)
        await bots.refreshNow(force: true)
        try #require(bots.botsByID["fixture-reviewer"]?.name == "Fixture Reviewer")
        let start = Date().addingTimeInterval(-70)
        let live = HermesSubagent(
            id: "review", name: "Verify access review rules and fixture permissions",
            goal: "Review the permission fixtures and check the expected outcomes.",
            profileID: "fixture-reviewer", status: "running", model: "gpt-4.1-mini", startedAt: start + 1,
            latestActivity: "Run access tests")
        let inventory = HermesSubagent(
            id: "inventory", name: "Configuration inventory", goal: "List the configuration inputs.",
            status: "completed", startedAt: start + 2, completedAt: start + 25,
            latestActivity: "Found three configuration files.", summary: "Found three configuration files.")
        model.isHermesConnected = true
        model.activeSubagents = [live]
        model.sessionAgents = [
            .init(id: "export", name: "Evidence export", goal: "Export the evidence", status: "running"),
            inventory,
        ]
        model.messages = [
            .init(role: .user, text: "Review project access", timestamp: start),
            .init(
                role: .hermes, text: "", timestamp: start + 30,
                activity: [
                    .init(
                        id: "find", name: "terminal", input: "python3 /workspace/project/scripts/find_inputs.py",
                        context: "python3 /workspace/project/scripts/find_inputs.py", startedAt: start + 4,
                        result: "Found three configuration files.", isComplete: true, completedAt: start + 8,
                        agentID: inventory.id, traceDuration: 4, traceTiming: .runtime),
                    .init(
                        id: "config", name: "read_file", input: "/workspace/project/settings/example.toml",
                        context: "/workspace/project/settings/example.toml", startedAt: start + 10,
                        result: "Read example.toml", isComplete: true, completedAt: start + 11,
                        agentID: inventory.id, traceDuration: 1, traceTiming: .runtime),
                    .init(
                        id: "read", name: "read_file", input: "requirements.md", context: "requirements.md",
                        startedAt: start + 5, result: "Read requirements", isComplete: true, completedAt: start + 6,
                        agentID: live.id, traceDuration: 1, traceTiming: .runtime),
                    .init(
                        id: "test", name: "terminal", input: "pytest tests/test_access.py", context: "pytest",
                        startedAt: start + 20, result: "2 failed, 18 passed", isComplete: true, completedAt: start + 30,
                        agentID: live.id, traceDuration: 10, traceTiming: .runtime, traceOutcome: "Failed"),
                ]),
        ]
        model.activeToolCalls = [
            .init(
                id: "retry", name: "terminal", input: "pytest tests/test_access.py",
                context: "pytest tests/test_access.py",
                startedAt: start + 40, isComplete: false, agentID: live.id, traceTiming: .runtime)
        ]
        let layouts: [(Double, DockThemeID)] = [
            (860, .clean), (516, .slate), (516, .glass), (516, .mono), (516, .cartoon), (658, .island), (440, .clean),
        ]
        for (width, skin) in layouts {
            DockThemeRuntime.current = skin
            DockThemeRuntime.revision &+= 1
            if width == 658 {
                model.sessionAgents.append(
                    HermesSubagent(
                        id: "checks",
                        goal:
                            "Check the configuration examples for missing values and report which fixtures need updates.",
                        status: "stale", model: "Fixture model", latestActivity: "Comparing the examples"))
            }
            if width == 440 {
                model.messages = []
                model.sessionAgents = []
                model.activeToolCalls = []
                model.agentActivities = [
                    .init(
                        id: UUID(), timestamp: start, agentID: live.id, kind: "subagent.start",
                        text: "", toolName: nil, handoffTarget: nil, traceTiming: .runtime),
                    .init(
                        id: UUID(), timestamp: start + 18, agentID: live.id, kind: "subagent.progress",
                        text: "Compared the fixture with the expected output", toolName: nil,
                        handoffTarget: nil, traceTiming: .runtime),
                    .init(
                        id: UUID(), timestamp: start + 32, agentID: live.id, kind: "subagent.tool",
                        text: "/workspace/project/fixtures/requirements.md", toolName: "read_file",
                        handoffTarget: nil, traceTiming: .runtime),
                ]
            }
            let view = SessionSubagentJournal(
                model: model, request: .init(workerID: width == 658 ? "checks" : live.id), botMode: bots
            ) { _, _ in
            }
            .frame(width: width, height: 650).dockThemedRoot()
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 650)
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = DockThemeStore.nsAppearance(for: skin)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80))
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: root.appendingPathComponent("journal-\(skin.rawValue)-\(Int(width)).png"))
        }
    }

    @Test func renderWaterfall() async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_TRACE_UI_DIR"] else {
            return
        }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let saved = DockThemeRuntime.current
        defer {
            DockThemeRuntime.current = saved
            DockThemeRuntime.revision &+= 1
        }
        let start = Date(timeIntervalSince1970: 1_000)
        func call(
            _ id: String, _ title: String, _ offset: Double, _ duration: Double, _ owner: String?
        )
            -> ActiveToolCall
        {
            ActiveToolCall(
                id: id, name: title,
                input: "Inspect the existing implementation and update the pricing page.",
                context: "",
                startedAt: start.addingTimeInterval(offset),
                result: "Updated the pricing page and checked the result.", isComplete: true,
                completedAt: start.addingTimeInterval(offset + duration), agentID: owner,
                traceDuration: duration, traceTiming: .observed,
                traceOutcome: id == "retry" ? "Failed" : nil)
        }
        let calls = [
            call("read", "Read brand voice", 1, 2, "writer"),
            call("figma", "Read pricing frames", 5, 2, "writer"),
            call("retry", "Draft plan copy", 8, 4, "writer"),
            call("draft", "Draft plan copy", 13, 11, "writer"),
            call("save", "Save draft", 25, 1.2, "writer"),
            call("branch", "Create branch", 14, 1.2, "coder"),
            call("page", "Write pricing page", 16, 17, "coder"),
            call("prices", "Create prices", 34, 1.4, "coder"),
            call("tests", "Run checkout tests", 36, 4, "coder"),
        ]
        let agents = [
            HermesSubagent(
                id: "writer", name: "Writer", goal: "Draft pricing copy", status: "completed",
                model: "Sonnet",
                startedAt: start, completedAt: start.addingTimeInterval(27), durationSeconds: 27),
            HermesSubagent(
                id: "coder", name: "Coder", goal: "Build the pricing page", status: "completed",
                model: "GPT",
                startedAt: start.addingTimeInterval(14), completedAt: start.addingTimeInterval(40),
                durationSeconds: 26),
        ]
        var turns = SessionTraceProjection.make(
            turns: [
                .init(id: "fixture", title: "Build the pricing page", start: start, calls: calls)
            ],
            live: [], agents: agents, working: false, connected: true)
        turns[0].rows.append(contentsOf: [
            SessionTraceRow(
                id: "bot:ember", kind: .agent, title: "Ember", timing: .unavailable,
                outcome: "Appeared in conversation", crewProfileID: "ember"),
            SessionTraceRow(
                id: "bot:lumen", kind: .agent, title: "Lumen", timing: .unavailable,
                outcome: "Appeared in conversation", crewProfileID: "lumen"),
        ])
        for theme: DockThemeID in [.clean, .island, .glass, .mono, .eInk] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            for width in [380.0, 760.0] {
                let view = SessionTraceCanvas(
                    turns: turns, connected: true, initialSelectionID: "tool:agent:5:coder:page"
                )
                .padding(.horizontal, 12)
                .frame(width: width, height: 800)
                .background(Color.dockCanvas).dockThemedRoot()
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: [.borderless], backing: .buffered,
                    defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                for _ in 0..<4 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(80))
                }
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(
                        to: root.appendingPathComponent("trace-\(theme.rawValue)-\(Int(width)).png")
                    )
                window.orderOut(nil)
            }
        }
    }
    @Test func renderOffscreenSteps() async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_TRACE_UI_DIR"] else { return }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let saved = DockThemeRuntime.current
        defer {
            DockThemeRuntime.current = saved
            DockThemeRuntime.revision &+= 1
        }
        let start = Date().addingTimeInterval(-7_800)
        let rows = [
            SessionTraceRow(
                id: "model", kind: .model, title: "Model call", start: start, duration: 15, timing: .observed),
            SessionTraceRow(
                id: "earlier", kind: .tool, title: "Run python3", start: start.addingTimeInterval(2_207),
                duration: 1, timing: .runtime, toolName: "terminal"),
            SessionTraceRow(
                id: "instant", kind: .tool, title: "Skill View", start: start.addingTimeInterval(7_680),
                duration: 0, timing: .runtime, toolName: "skill_view"),
            SessionTraceRow(
                id: "live", kind: .compaction, title: "Compacting context", start: start.addingTimeInterval(7_690),
                timing: .observed, active: true),
            SessionTraceRow(
                id: "missing-duration", kind: .tool, title: "Tool without duration",
                start: start.addingTimeInterval(7_790), timing: .unavailable),
        ]
        for theme: DockThemeID in [.clean, .island, .glass, .mono, .eInk, .notebook] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            for width in [380.0, 760.0] {
                for selection: String? in [nil, "earlier"] {
                    let view = SessionTraceCanvas(
                        turns: [.init(id: "long", title: "Long request", start: start, rows: rows)],
                        connected: true, isVisible: false, initialSelectionID: selection, listMaxHeight: 240
                    )
                    .padding(.horizontal, 12).frame(width: width, height: 800)
                    .background(Color.dockCanvas).dockThemedRoot()
                    let host = NSHostingView(rootView: view)
                    host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
                    let window = NSWindow(
                        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.contentView = host
                    window.orderFrontRegardless()
                    for _ in 0..<4 {
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(80))
                    }
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let state = selection == nil ? "live" : "selected"
                    try #require(bitmap.representation(using: .png, properties: [:]))
                        .write(
                            to: root.appendingPathComponent(
                                "trace-offscreen-\(theme.rawValue)-\(Int(width))-\(state).png"))
                    window.orderOut(nil)
                }
            }
        }
    }

    @Test func renderLiveGrowth() async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_TRACE_UI_DIR"] else {
            return
        }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let saved = DockThemeRuntime.current
        defer {
            DockThemeRuntime.current = saved
            DockThemeRuntime.revision &+= 1
        }
        DockThemeRuntime.current = .island
        DockThemeRuntime.revision &+= 1
        let start = Date().addingTimeInterval(-18)
        let call = ActiveToolCall(
            id: "live", name: "terminal", input: "swift test", context: "swift test",
            startedAt: start.addingTimeInterval(4), isComplete: false, agentID: "coder",
            traceTiming: .observed)
        let agent = HermesSubagent(
            id: "coder", name: "Coder", goal: "Run focused checks", status: "running",
            startedAt: start)
        let turns = SessionTraceProjection.make(
            turns: [.init(id: "live", title: "Run focused checks", start: start)],
            live: [call], agents: [agent], working: true, connected: true)
        let host = NSHostingView(
            rootView: SessionTraceCanvas(turns: turns, connected: true)
                .padding(.horizontal, 12).frame(width: 760, height: 640).background(
                    Color.dockCanvas
                ).dockThemedRoot())
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 640)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for frame in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(
                    to: root.appendingPathComponent(String(format: "trace-live-%02d.png", frame)))
        }
    }

}

@MainActor
private final class SubagentRosterFixtureRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "profiles.list" {
            return ["profiles": [["name": "fixture-reviewer", "display_name": "Fixture Reviewer"]]]
        }
        return [:]
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
}
