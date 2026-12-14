import Combine
import Foundation

/// Local messaging gateway, independent of Herm's `hermes serve` connection.
/// Always targets the default profile (the host gateway), never a selected chat.
enum HermesGatewayCommand: Sendable {
    case status, restart

    var arguments: [String] {
        ["hermes", "-p", "default", "gateway", self == .status ? "status" : "restart"]
    }

    var timeout: TimeInterval { self == .status ? 15 : 90 }
}

struct HermesGatewayProcessStatus: Equatable, Sendable {
    enum State: String, Sendable {
        case running = "Running"
        case stopped = "Stopped"
        case unavailable = "Status unavailable"
    }

    var state: State = .unavailable
    var isManaged = false
    var processID: Int?

    /// Recognize only verified macOS CLI messages. Exit zero alone does not
    /// mean running; a registered launchd definition alone does not either.
    static func parse(_ output: String) -> Self {
        let clean = output.replacingOccurrences(
            of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let primary = clean.components(separatedBy: "Other profiles:")[0]
        let lines = primary.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let managed = lines.contains { $0.hasPrefix("Launchd plist: ") && $0.hasSuffix("/ai.hermes.gateway.plist") }
        let running = lines.first { line in
            line.range(
                of:
                    #"^(?:✓ Gateway is supervised by launchd|✓ Gateway is running|✓ Detached fallback process is running|Detached gateway process is running|Note: a detached gateway process is running) \(PID:? [1-9][0-9]*(?:, [1-9][0-9]*)*\)$"#,
                options: .regularExpression) != nil
        }
        if let running, let range = running.range(of: #"[1-9][0-9]*"#, options: .regularExpression) {
            return Self(state: .running, isManaged: managed, processID: Int(running[range]))
        }
        if lines.contains("✗ Gateway is not running") || lines.contains("✗ No fallback process is running")
            || lines.contains("✗ Gateway service is not loaded")
        {
            return Self(state: .stopped, isManaged: managed)
        }
        return Self(state: .unavailable, isManaged: managed)
    }
}

struct HermesGatewayCommandResult: Sendable {
    var succeeded: Bool
    var output: String = ""
    var diagnostic: String?
}

@MainActor
final class HermesGatewayLifecycleModel: ObservableObject {
    @Published private(set) var status = HermesGatewayProcessStatus()
    @Published private(set) var isRefreshing = false
    @Published private(set) var isRestarting = false
    @Published private(set) var hasChecked = false
    @Published private(set) var error: String?

    private let run: (HermesGatewayCommand) async -> HermesGatewayCommandResult
    private let pause: () async -> Void

    init(
        pause: @escaping () async -> Void = { try? await Task.sleep(for: .seconds(2)) },
        run: @escaping (HermesGatewayCommand) async -> HermesGatewayCommandResult = HermesGatewayLifecycleModel
            .runCommand
    ) {
        self.run = run
        self.pause = pause
    }

    var canRestart: Bool { status.isManaged && !isRefreshing && !isRestarting }
    var label: String { isRestarting ? "Restarting…" : (hasChecked ? status.state.rawValue : "Checking…") }
    var detail: String {
        if let error { return error }
        if isRestarting { return "Waiting for the default-profile messaging gateway to restart." }
        if !hasChecked { return "Checking the default-profile messaging gateway." }
        if status.state == .unavailable {
            return "Hermes did not return a recognized process status. Refresh to check again."
        }
        let process = status.processID.map { "PID \($0)" }
        let service = status.isManaged ? "Launchd service registered" : "Restart manual gateways in Terminal"
        return [process, service].compactMap { $0 }.joined(separator: " · ")
    }

    func refresh() async {
        guard !isRefreshing, !isRestarting else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await readStatus()
    }

    func restart() async {
        guard canRestart else { return }
        isRestarting = true
        error = nil
        defer { isRestarting = false }

        // Recheck ownership before launching: a manual gateway restart can run
        // in the foreground indefinitely on some Hermes releases.
        await readStatus()
        guard status.isManaged else {
            error = "Restart unavailable: Hermes could not verify a launchd service. Refresh and try again."
            return
        }
        let previousProcessID = status.processID
        let result = await run(.restart)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        for attempt in 0..<15 {
            await readStatus()
            if !result.succeeded || restartVerified(previousProcessID) { break }
            if attempt == 14 || ContinuousClock.now >= deadline || Task.isCancelled { break }
            await pause()
        }
        if !result.succeeded {
            error =
                result.diagnostic
                ?? "Gateway restart failed or timed out. Check `hermes gateway status` in Terminal, then retry."
        } else if !restartVerified(previousProcessID) {
            error =
                "Restart command finished, but a replacement gateway is not confirmed running. Refresh to check again."
        }
    }

    private func restartVerified(_ previousProcessID: Int?) -> Bool {
        status.state == .running && status.processID != previousProcessID
    }

    private func readStatus() async {
        // The CLI below runs on this Mac; a remote backend's messaging gateway lives on its host.
        guard GatewayConnectionStore.isLocalBackend else {
            hasChecked = true
            status = .init()
            error = "The messaging gateway runs on the remote Hermes host. Manage it there with `hermes gateway`."
            return
        }
        let result = await run(.status)
        hasChecked = true
        status = result.succeeded ? .parse(result.output) : .init()
        // A restart error remains visible through automatic status refreshes.
        if (!result.succeeded || (status.state == .unavailable && result.diagnostic != nil))
            && (error == nil || error?.hasPrefix("Gateway status could not") == true)
        {
            let detail = result.diagnostic ?? "Check that the Hermes CLI is installed and try refreshing."
            error = "Gateway status could not be read. " + detail
        } else if result.succeeded && error?.hasPrefix("Gateway status could not") == true {
            error = nil
        }
    }

    /// Run outside the gateway so restarting it cannot sever the command's transport.
    nonisolated static func runCommand(_ command: HermesGatewayCommand) async -> HermesGatewayCommandResult {
        guard
            let result = try? await HermesLocalProcess.capture(
                "/usr/bin/env", arguments: command.arguments, timeout: command.timeout,
                environment: HermesEnvironment.processEnvironment(), capturesDiagnostic: true)
        else { return .init(succeeded: false) }
        return .init(
            succeeded: result.code == 0, output: String(decoding: result.data, as: UTF8.self),
            diagnostic: result.diagnostic)
    }
}
