import Darwin
import Foundation

/// Registers metadata with the local Hermes Agent, not with Herm's private chat backend.
@MainActor
struct HermesGatewayRegistry {
    enum ControlVerb: String {
        case status = "webapp-status"
        case launch = "webapp-launch"
    }
    typealias Control = @MainActor (ControlVerb) async throws -> [String: Any]
    typealias HTTP = @MainActor (URLRequest) async throws -> (Int, [String: Any])

    private let control: Control
    private let request: HTTP
    private static let session = URLSession(
        configuration: .ephemeral, delegate: GatewaySessionDelegate(), delegateQueue: nil)

    init(control: @escaping Control = Self.query, request: @escaping HTTP = Self.send) {
        self.control = control
        self.request = request
    }

    func register(_ settings: GatewayConnectionSettings, sessionToken: String? = nil) async throws {
        let settings = try settings.validated()
        let payload = try Self.payload(settings, sessionToken: sessionToken)
        let status = try await control(.status)
        guard status["state"] as? String == "serving",
            let base = Self.loopbackOrigin(status["url"] as? String)
        else {
            throw Self.unavailable(
                "The local Hermes Agent Webapp is off or unavailable. Start it to register this gateway.")
        }

        let handoff = try await control(.launch)
        guard handoff["sign_in"] as? Bool != true,
            let launch = handoff["url"] as? String,
            Self.loopbackOrigin(launch) == base,
            let components = URLComponents(string: launch),
            components.path == "/webapp/launch",
            let fragment = components.percentEncodedFragment,
            let ticket = URLComponents(string: "?" + fragment)?.queryItems?.first(where: { $0.name == "ticket" })?
                .value,
            Self.isCredential(ticket)
        else { throw Self.unavailable("The local Hermes Agent did not offer a private Webapp session.") }

        var redeem = URLRequest(url: base.appendingPathComponent("webapp/window-session"), timeoutInterval: 10)
        redeem.httpMethod = "POST"
        redeem.setValue(base.absoluteString, forHTTPHeaderField: "Origin")
        redeem.setValue(ticket, forHTTPHeaderField: "X-Hermes-Window-Ticket")
        let (redeemStatus, access) = try await request(redeem)
        guard redeemStatus == 200, let token = access["token"] as? String, Self.isCredential(token) else {
            throw Self.unavailable("Hermes Agent did not authorize the registry request.")
        }
        let registry = base.appendingPathComponent("api/gateway-connections")
        var read = URLRequest(url: registry, timeoutInterval: 10)
        read.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        let (readStatus, existing) = try await request(read)
        guard readStatus == 200, let rows = existing["connections"] as? [[String: Any]] else {
            throw Self.unavailable("The local Hermes Agent did not provide its saved gateway registry.")
        }
        if rows.contains(where: { Self.matches($0, settings: settings) }) { return }

        // Don't set a primary, start a tunnel, or modify an existing registry entry.
        var save = read
        save.httpMethod = "POST"
        save.setValue("application/json", forHTTPHeaderField: "Content-Type")
        save.setValue(base.absoluteString, forHTTPHeaderField: "Origin")
        save.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (saveStatus, receipt) = try await request(save)
        guard saveStatus == 200, receipt["ok"] as? Bool == true,
            let connection = receipt["connection"] as? [String: Any], Self.matches(connection, settings: settings)
        else {
            throw Self.unavailable(
                "Hermes Agent did not confirm the registration. Check its registry for a conflicting entry.")
        }
    }

    private static func payload(_ settings: GatewayConnectionSettings, sessionToken: String?) throws -> [String: Any] {
        var payload: [String: Any] = ["kind": settings.mode.rawValue, "label": settings.name]
        switch settings.mode {
        case .local:
            throw unavailable("This device is already managed by Hermes Agent.")
        case .ssh:
            let profile = settings.remoteProfile
            guard
                profile.isEmpty
                    || (profile.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) != nil
                        && !["hermes", "test", "tmp", "root", "sudo"].contains(profile))
            else { throw unavailable("The saved remote profile is not supported by the Hermes Agent registry.") }
            let target = settings.sshDestination
            payload["host"] = target.host
            payload["user"] = target.user
            payload["port"] = target.port
            payload["keyPath"] = settings.sshKeyPath
            payload["remoteHermesPath"] = settings.remoteHermesPath
            payload["remoteProfile"] = profile
        case .remote, .cloud:
            payload["url"] = registryURL(settings.remoteURL)
            if settings.mode == .remote && settings.authentication == .token {
                guard let sessionToken, !sessionToken.isEmpty else { throw GatewayConnectionError.missingToken }
                payload["authMode"] = "token"
                payload["token"] = sessionToken
            } else {
                payload["authMode"] = "oauth"
                if settings.mode == .cloud { payload["org"] = settings.cloudOrganization }
            }
        }
        return payload
    }

    private static func matches(_ row: [String: Any], settings: GatewayConnectionSettings) -> Bool {
        guard row["kind"] as? String == settings.mode.rawValue, row["label"] as? String == settings.name else {
            return false
        }
        if settings.mode != .ssh {
            let tokenAuth = settings.mode == .remote && settings.authentication == .token
            return row["url"] as? String == registryURL(settings.remoteURL)
                && row["authMode"] as? String == (tokenAuth ? "token" : "oauth")
                && (!tokenAuth || row["tokenSet"] as? Bool == true)
                && (settings.mode != .cloud || (row["org"] as? String ?? "") == settings.cloudOrganization)
        }
        let target = settings.sshDestination
        return row["host"] as? String == target.host && (row["user"] as? String ?? "") == target.user
            && (row["port"] as? Int ?? 22) == target.port && (row["keyPath"] as? String ?? "") == settings.sshKeyPath
            && (row["remoteProfile"] as? String ?? "") == settings.remoteProfile
            && (row["remoteHermesPath"] as? String ?? "") == settings.remoteHermesPath
    }

    private static func registryURL(_ value: String) -> String {
        guard var parts = URLComponents(string: value) else { return value }
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.string ?? value
    }

    private static func loopbackOrigin(_ value: String?) -> URL? {
        guard let value, let parts = URLComponents(string: value),
            parts.scheme == "http", let host = parts.host, ["127.0.0.1", "localhost", "[::1]"].contains(host),
            parts.user == nil, parts.password == nil, let port = parts.port, (1...65535).contains(port)
        else { return nil }
        return URL(string: "http://\(host):\(port)")
    }

    private static func isCredential(_ value: String) -> Bool {
        value.utf8.count == 43
            && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
    }

    private static func unavailable(_ message: String) -> GatewayConnectionError { .unavailable(message) }

    private static func send(_ request: URLRequest) async throws -> (Int, [String: Any]) {
        let (data, response) = try await session.data(for: request)
        return (
            (response as? HTTPURLResponse)?.statusCode ?? 0,
            (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        )
    }

    private static func query(_ verb: ControlVerb) async throws -> [String: Any] {
        let home = HermesDesktopPluginCatalog.defaultHome().resolvingSymlinksInPath()
        let root =
            home.deletingLastPathComponent().lastPathComponent == "profiles"
            ? home.deletingLastPathComponent().deletingLastPathComponent() : home
        let path = root.appendingPathComponent("gateway.sock").path
        let data = try await Task.detached(priority: .utility) {
            try readControl(path, verb: verb.rawValue)
        }.value
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            reply["id"] as? Int == 1, reply["ok"] as? Bool == true, let result = reply["result"] as? [String: Any]
        else { throw Self.unavailable("The local Hermes Agent did not accept the Webapp control request.") }
        return result
    }

    nonisolated private static func readControl(_ path: String, verb: String) throws -> Data {
        let unavailable = GatewayConnectionError.unavailable("Could not reach the local Hermes Agent control socket.")
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == getuid(),
            info.st_mode & S_IFMT == S_IFSOCK, info.st_mode & 0o077 == 0
        else { throw unavailable }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        var noSignal: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw unavailable }
        var address = sockaddr_un()
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        guard
            withUnsafePointer(
                to: &address,
                {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }) == 0
        else { throw unavailable }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { throw unavailable }

        let line = Data("{\"protocol\":1,\"id\":1,\"verb\":\"\(verb)\",\"params\":{}}\n".utf8)
        guard line.withUnsafeBytes({ Darwin.send(fd, $0.baseAddress, $0.count, 0) }) == line.count else {
            throw unavailable
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = ContinuousClock.now + .seconds(5)
        while response.count < 65_536 && ContinuousClock.now < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { throw unavailable }
            response.append(contentsOf: buffer.prefix(count))
            if let end = response.firstIndex(of: 10) { return response.prefix(upTo: end) }
        }
        throw unavailable
    }
}
