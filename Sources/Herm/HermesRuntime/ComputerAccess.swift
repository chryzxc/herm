import Combine
import Foundation

/// One foreground chat per socket. A tool grant never authorizes a shell script on its own.
@MainActor
final class ComputerAccess: ObservableObject {
    struct Approval: Identifiable {
        let id: String
        let title: String
        let details: String
        let deadline: Date
    }
    @Published private(set) var scope: ComputerScope?
    @Published private(set) var pending: Approval?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    private var generation = UUID()
    private var grant: String?
    private var expiry = Date.distantPast
    private var decision: CheckedContinuation<Bool, Never>?
    private var operation: Task<Void, Never>?
    private var requestID: String?
    private var execID: String?

    static func response(id: String, result: [String: Any]?) -> [String: Any] {
        if let result { return ["jsonrpc": "2.0", "id": id, "result": result] }
        // Hermes retries 4403 with a fresh grant. Never replay a refusal or cancellation.
        return [
            "jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "Device request refused or cancelled"],
        ]
    }

    func reset() {
        generation = UUID()
        scope = nil
        busy = false
        grant = nil
        message = ""
        operation?.cancel()
        operation = nil
        requestID = nil
        execID = nil
        decide(false, id: pending?.id)
    }

    func disable(_ gateway: HermesGateway) {
        let old = scope
        reset()
        guard let old else { return }
        let connection = gateway.connectionIdentity
        let token = generation
        busy = true
        Task {
            defer { if generation == token { busy = false } }
            guard gateway.isCurrentConnection(connection), generation == token else { return }
            do {
                _ = try await gateway.request(
                    HermesFeatureIDs.ID.clientCapabilities.rawValue,
                    params: [
                        "server_requests": true,
                        "device": ["mode": "off", "device_id": old.deviceID],
                    ])
            } catch {
                if generation == token { message = "Off locally. Gateway withdrawal not confirmed." }
            }
        }
    }

    func enable(_ target: ComputerScope, gateway: HermesGateway) async {
        guard !busy, scope == nil, !gateway.isLocal, gateway.desktopBase != nil else { return }
        let connection = gateway.connectionIdentity
        let token = generation
        busy = true
        message = ""
        defer { if generation == token { busy = false } }
        do {
            let caps = try await gateway.request(
                HermesFeatureIDs.ID.clientCapabilities.rawValue, params: ["server_requests": true])
            guard caps["device_bridge_profiles"] as? Bool == true, caps["device_bridge_connections"] as? Bool == true,
                gateway.isCurrentConnection(connection), generation == token
            else { throw CancellationError() }
            let roster = try await gateway.request(
                HermesFeatureIDs.ID.profilesList.rawValue, params: ["include_sessions": false])
            guard let rows = roster["profiles"] as? [[String: Any]], gateway.isCurrentConnection(connection),
                generation == token
            else { throw CancellationError() }
            let names = rows.compactMap { $0["name"] as? String }
            guard names.count == rows.count, names.contains(target.profile) else { throw CancellationError() }
            let info = ProcessInfo.processInfo
            #if arch(arm64)
                let arch = "arm64"
            #else
                let arch = "x86_64"
            #endif
            let device: [String: Any] = [
                "device_id": target.deviceID, "connection_id": connection.uuidString,
                "mode": "ask", "off_profiles": names.filter { $0 != target.profile }, "os": "macos",
                "os_version": info.operatingSystemVersionString, "hostname": info.hostName, "arch": arch,
                "username": NSUserName(), "home": NSHomeDirectory(), "cwd": NSHomeDirectory(), "shell": "/bin/bash",
                "shell_available": true, "temp_dir": NSTemporaryDirectory(), "computer_use": false,
            ]
            try Task.checkCancellation()
            scope = target
            let response = try await gateway.request(
                HermesFeatureIDs.ID.clientCapabilities.rawValue, params: ["server_requests": true, "device": device])
            guard generation == token, gateway.isCurrentConnection(connection),
                response["device_bridge"] as? Bool == true
            else { throw CancellationError() }
        } catch {
            if generation == token {
                disable(gateway)
                message = "This connection could not enable profile-scoped execution."
            }
        }
    }

    func decide(_ allow: Bool, id: String?) {
        guard let pending, id == pending.id else { return }
        self.pending = nil
        decision?.resume(returning: allow && Date() < pending.deadline)
        decision = nil
    }

    private func ask(title: String, details: String, seconds: Double) async -> Bool {
        guard !Task.isCancelled, seconds > 0 else { return false }
        let id = UUID().uuidString
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { decide(false, id: id) }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            decision = continuation
            pending = Approval(id: id, title: title, details: details, deadline: Date().addingTimeInterval(seconds))
        }
    }

    func cancel(_ id: String) {
        guard requestID == id else { return }
        operation?.cancel()
        decide(false, id: pending?.id)
    }

    func receive(_ method: String, id: String, params: [String: Any], reply: @escaping ([String: Any]?) -> Void) {
        guard let scope, scope.matches(params), !busy else {
            reply(nil)
            return
        }
        if method == "device.cancel" {
            let matches = execID != nil && execID == params["exec_id"] as? String
            if matches, let requestID { cancel(requestID) }
            reply(["cancelled": matches])
            return
        }
        if method == "device.release", scope.accepts(params, grant: grant) {
            grant = nil
            if let requestID { cancel(requestID) }
            reply(["released": true])
            return
        }
        guard operation == nil else {
            reply(nil)
            return
        }
        let token = generation
        requestID = id
        operation = Task {
            defer {
                if generation == token {
                    operation = nil
                    requestID = nil
                    execID = nil
                }
            }
            guard generation == token, !Task.isCancelled else {
                reply(nil)
                return
            }
            if method == "device.authorize", let summary = params["summary"] as? String,
                let detail = params["detail"] as? String, detail.utf8.count <= 65536
            {
                grant = nil
                guard
                    await ask(
                        title: "Allow this tool to request commands?", details: summary + "\n" + detail, seconds: 90),
                    generation == token, !Task.isCancelled
                else {
                    reply(["denied": true])
                    return
                }
                let once = UUID().uuidString
                grant = once
                expiry = Date().addingTimeInterval(300)
                reply(["grant": once, "scope": "once", "expires_in_s": 300])
                return
            }
            guard method == "device.exec", scope.accepts(params, grant: grant), Date() < expiry,
                let execution = params["exec_id"] as? String, !execution.isEmpty,
                let command = params["command"] as? String, command.utf8.count <= 65536, !command.contains("\0")
            else {
                reply(nil)
                return
            }
            execID = execution
            let stdin = params["stdin"] as? String ?? ""
            let cwd = params["cwd"] as? String ?? NSHomeDirectory()
            guard stdin.utf8.count <= 512, cwd.hasPrefix("/"), !cwd.contains("\0") else {
                reply(nil)
                return
            }
            let timeout = min(120, max(1, params["timeout_s"] as? Int ?? 30))
            let shell = params["login"] as? Bool == true ? "-lc" : "-c"
            let details =
                "Directory: \(cwd.debugDescription)\n/bin/bash \(shell)\n\(command.debugDescription)\nInput: \(stdin.debugDescription)"
            let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
            guard await ask(title: "Run on this Mac and return output?", details: details, seconds: Double(timeout)),
                generation == token, !Task.isCancelled, scope.accepts(params, grant: grant), Date() < expiry
            else {
                reply(nil)
                return
            }
            let remaining = ContinuousClock.now.duration(to: deadline) / Duration.seconds(1)
            guard remaining > 0 else {
                reply(nil)
                return
            }
            do {
                let result = try await HermesLocalProcess.captureInMemory(
                    "/bin/bash",
                    arguments: [
                        "-c", #"cd -- "$1" || exit 1; exec /bin/bash "$2" "$3" 2>&1"#, "herm", cwd, shell, command,
                    ],
                    timeout: remaining,
                    environment: [
                        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                        "HOME": NSHomeDirectory(), "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                        "LANG": "en_US.UTF-8",
                    ],
                    input: Data(stdin.utf8))
                guard generation == token, !Task.isCancelled else { throw CancellationError() }
                reply([
                    "output": String(decoding: result.data, as: UTF8.self), "exit_code": Int(result.code),
                    "truncated": false,
                ])
            } catch {
                // RPC errors mean “not run” upstream, but the process may have already made changes.
                reply(["exit_code": 1, "output": "Local command failed or stopped. Check its effects before retrying."])
            }
        }
    }
}
