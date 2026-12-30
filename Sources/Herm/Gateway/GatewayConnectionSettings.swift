import Combine
import CryptoKit
import Foundation

struct GatewayConnectionSettings: Codable, Equatable, Identifiable {
    enum Mode: String, Codable, CaseIterable {
        case local, remote, ssh, cloud

        var supportsAlongside: Bool { self != .local }
    }

    enum Endpoint: Hashable {
        case local
        case url(String)
        case ssh(host: String, user: String, port: Int, hermesPath: String, profile: String)
    }
    enum Authentication: String, Codable, CaseIterable { case token, signIn }
    var id = UUID().uuidString
    var name = "Local"
    var mode: Mode = .local
    var remoteURL = ""
    var authentication: Authentication = .token
    var sshHost = ""
    var sshUser = ""
    var sshPort = 22
    var sshKeyPath = ""
    var remoteHermesPath = ""
    var remoteProfile = ""
    var cloudOrganization = ""
    var connectsAlongside: Bool?

    /// Call with validated settings. Only fields used by the selected transport
    /// participate; the form may retain fields from a different mode.
    var presentationDefaults: UserDefaults {
        mode == .local ? .standard : UserDefaults(suiteName: "herm.gateway." + id)!
    }

    func scopedFile(_ legacy: URL) -> URL {
        guard mode != .local else { return legacy }
        let namespace = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return legacy.deletingLastPathComponent().appendingPathComponent("gateways")
            .appendingPathComponent(namespace).appendingPathComponent(legacy.lastPathComponent)
    }

    var endpoint: Endpoint {
        switch mode {
        case .local: return .local
        case .remote, .cloud: return .url(remoteURL)
        case .ssh:
            let target = sshDestination
            return .ssh(
                host: target.host, user: target.user, port: target.port, hermesPath: remoteHermesPath,
                profile: remoteProfile)
        }
    }

    func usesSameTransport(as other: Self) -> Bool {
        guard mode == other.mode, endpoint == other.endpoint else { return false }
        switch mode {
        case .ssh: return sshKeyPath == other.sshKeyPath
        case .remote: return authentication == other.authentication
        case .local, .cloud: return true
        }
    }

    static func normalizedURL(_ text: String) throws -> URL {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = text.contains("://")
        if !hasScheme { text = "https://" + text }
        guard var parts = URLComponents(string: text),
            ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
            let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            parts.port.map({ (1...65535).contains($0) }) ?? true
        else {
            throw GatewayConnectionError.invalidURL
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        let isLoopback = ["localhost", "127.0.0.1", "[::1]"].contains(host.lowercased())
        if !hasScheme && isLoopback { parts.scheme = "http" }
        guard parts.scheme == "https" || isLoopback else { throw GatewayConnectionError.insecureURL }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url else { throw GatewayConnectionError.invalidURL }
        return url
    }

    static func endpoint(_ base: URL, _ path: String) throws -> URL {
        let base = try normalizedURL(base.absoluteString)
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
            let url = URL(string: base.absoluteString + path), url.host == base.host
        else {
            throw GatewayConnectionError.invalidURL
        }
        return url
    }

    func validated() throws -> Self {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.name.isEmpty { copy.name = mode == .local ? "Local" : mode.rawValue.capitalized }
        switch mode {
        case .local: break
        case .remote, .cloud:
            copy.remoteURL = try Self.normalizedURL(remoteURL).absoluteString
            if mode == .cloud { copy.authentication = .signIn }
        case .ssh:
            copy.sshHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let allowed = CharacterSet(
                charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:@[]")
            guard !copy.sshHost.isEmpty, !copy.sshHost.hasPrefix("-"),
                copy.sshHost.unicodeScalars.allSatisfy(allowed.contains),
                !sshUser.hasPrefix("-"), sshUser.unicodeScalars.allSatisfy(allowed.contains),
                (1...65535).contains(sshPort), (1...65535).contains(copy.sshDestination.port),
                !copy.sshDestination.host.isEmpty, !copy.sshDestination.host.hasPrefix("-"),
                remoteProfile.isEmpty
                    || remoteProfile.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]*$"#, options: .regularExpression) != nil,
                !sshKeyPath.contains("\n"), !remoteHermesPath.contains("\n")
            else {
                throw GatewayConnectionError.invalidSSH
            }
        }
        return copy
    }

    /// Both the gateway bridge and native OpenSSH must resolve a pasted user@host:port the same way.
    var sshDestination: (host: String, user: String, port: Int) {
        let parts = sshHost.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(parts.last ?? "")
        let user = sshUser.isEmpty && parts.count == 2 ? String(parts[0]) : sshUser
        // Bare IPv6 has multiple colons. Only bracketed IPv6 can carry an inline port.
        guard address.first == "[" || address.filter({ $0 == ":" }).count <= 1,
            let components = URLComponents(string: "ssh://" + address),
            let host = components.host
        else { return (address, user, sshPort) }
        let port = sshPort == 22 ? components.port ?? sshPort : sshPort
        return (host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), user, port)
    }

    /// Options shared by Herm's own `ssh` processes (terminals, port forwards),
    /// ending at the `--` before the target. Key-based auth only, like the bridge.
    var sshOptions: [String] {
        let target = sshDestination
        var options = [
            "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30", "-p", String(target.port),
        ]
        if !sshKeyPath.isEmpty { options += ["-i", NSString(string: sshKeyPath).expandingTildeInPath] }
        return options + ["--", target.user.isEmpty ? target.host : target.user + "@" + target.host]
    }
}

enum GatewayConnectionError: LocalizedError, Equatable {
    case invalidURL, insecureURL, invalidSSH, missingToken
    case starting
    case storage(Int32)
    case unavailable(String)
    var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter an HTTP or HTTPS gateway URL without credentials, query parameters, or a fragment."
        case .insecureURL:
            "Remote gateways require HTTPS to protect credentials. Use HTTPS or an SSH connection; HTTP is allowed only on localhost, 127.0.0.1, or [::1]."
        case .invalidSSH: "Enter a valid SSH host, user, port, and profile. Use key-based SSH authentication."
        case .missingToken: "Enter a session token, or choose Sign in for a hosted gateway."
        case .starting: "The local Hermes Agent gateway is starting. Retrying…"
        case .storage(let status): "Could not access the gateway token in Keychain (\(status))."
        case .unavailable(let message): message
        }
    }
}

enum GatewayTokenStore {
    private static let service = "io.github.chryzxc.Herm.gateway"
    static func read(_ account: String) async throws -> String? {
        try await HermKeychain.read(service: service, account: account)
    }
    static func write(_ account: String, _ token: String) async throws {
        try await HermKeychain.write(service: service, account: account, value: token)
    }
    static func remove(_ account: String) async throws {
        try await HermKeychain.remove(service: service, account: account)
    }
}

@MainActor
final class GatewayConnectionStore: ObservableObject {
    enum SaveTarget {
        case main
        case alongside
        case localAndAlongside
    }

    static let shared = GatewayConnectionStore(registerNewGateway: { settings, token in
        try await HermesGatewayRegistry().register(settings, sessionToken: token)
    })
    @Published private(set) var selected = GatewayConnectionSettings()
    @Published private(set) var connections: [GatewayConnectionSettings] = []
    @Published private(set) var error: String?
    let launchSettings: GatewayConnectionSettings
    /// Only Local mode shares this Mac's files, Hermes home, and loopback with
    /// the backend. Mac-only features gate on this; switching modes relaunches,
    /// so it is read once and safe off the main actor.
    nonisolated static let backendSettings =
        loadLaunchSettings(defaults: .standard, environment: ProcessInfo.processInfo.environment).settings
    nonisolated static let isLocalBackend = backendSettings.mode == .local
    let environmentOverride: Bool
    let launchToken: String?
    private let defaults: UserDefaults
    private let readToken: (String) async throws -> String?
    private let writeToken: (String, String) async throws -> Void
    private let registerNewGateway: ((GatewayConnectionSettings, String?) async throws -> Void)?
    private var isSaving = false
    private nonisolated static let settingsKey = "gateway.connection"
    private static let connectionsKey = "gateway.savedConnections"

    init(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        readToken: @escaping (String) async throws -> String? = GatewayTokenStore.read,
        writeToken: @escaping (String, String) async throws -> Void = GatewayTokenStore.write,
        registerNewGateway: ((GatewayConnectionSettings, String?) async throws -> Void)? = nil
    ) {
        self.defaults = defaults
        self.readToken = readToken
        self.writeToken = writeToken
        self.registerNewGateway = registerNewGateway
        environmentOverride = !(environment["HERMES_DESKTOP_REMOTE_URL"] ?? "").isEmpty
        launchToken = environmentOverride ? environment["HERMES_DESKTOP_REMOTE_TOKEN"] : nil
        let (settings, loadError) = Self.loadLaunchSettings(defaults: defaults, environment: environment)
        launchSettings = settings
        selected = settings
        error = loadError
        if let data = defaults.data(forKey: Self.connectionsKey) {
            connections = (try? JSONDecoder().decode([GatewayConnectionSettings].self, from: data)) ?? []
        }
    }

    nonisolated static func loadLaunchSettings(defaults: UserDefaults, environment: [String: String])
        -> (settings: GatewayConnectionSettings, error: String?)
    {
        var settings = GatewayConnectionSettings()
        var loadError: String?
        if let data = defaults.data(forKey: settingsKey) {
            do {
                settings = try JSONDecoder().decode(GatewayConnectionSettings.self, from: data)
                settings = try settings.validated()
            } catch {
                if settings.mode == .local { settings.mode = .remote }
                loadError = "Saved gateway settings could not be read. Save a valid connection to recover."
            }
        }
        if !(environment["HERMES_DESKTOP_REMOTE_URL"] ?? "").isEmpty {
            settings.mode = .remote
            settings.name = "Startup override"
            settings.remoteURL = environment["HERMES_DESKTOP_REMOTE_URL"] ?? ""
            settings.authentication = .token
            settings.id =
                "override-"
                + SHA256.hash(data: Data(settings.remoteURL.utf8)).map { String(format: "%02x", $0) }.joined()
            do {
                settings = try settings.validated()
                loadError = nil
            } catch { loadError = error.localizedDescription }
        }
        return (settings, loadError)
    }

    func token(for settings: GatewayConnectionSettings, draft: String = "") async throws -> String {
        let token = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let value =
            try await token.isEmpty
            ? readToken(GatewayConnectionSettings.normalizedURL(settings.remoteURL).absoluteString) ?? "" : token
        guard !value.isEmpty, !value.contains("\r"), !value.contains("\n") else {
            throw GatewayConnectionError.missingToken
        }
        return value
    }

    func save(_ settings: GatewayConnectionSettings, token: String) async throws {
        _ = try await persist(settings, token: token, target: .main)
    }

    @discardableResult
    func saveAlongside(_ settings: GatewayConnectionSettings, token: String) async throws -> GatewayConnectionSettings {
        try await persist(settings, token: token, target: .alongside)
    }

    @discardableResult
    func useLocalKeepingMain() async throws -> GatewayConnectionSettings {
        try await persist(selected, token: "", target: .localAndAlongside)
    }

    func setEnabled(_ connection: GatewayConnectionSettings, enabled: Bool) throws -> GatewayConnectionSettings {
        var updated = try savedForManagement(connection)
        if enabled { try validateAdditional(updated, mainGateways: [launchSettings, selected]) }
        updated.connectsAlongside = enabled
        try writeConnections(replacing(updated, in: connections))
        return updated
    }

    func makeMain(_ connection: GatewayConnectionSettings) throws {
        var main = try savedForManagement(connection)
        guard main.endpoint != launchSettings.endpoint else {
            throw GatewayConnectionError.unavailable("This is already your main gateway.")
        }
        let otherEnabled = connections.filter { $0.id != main.id && $0.connectsAlongside == true } + [launchSettings]
        guard !otherEnabled.contains(where: { $0.name.caseInsensitiveCompare(main.name) == .orderedSame }) else {
            throw GatewayConnectionError.unavailable("Enter a unique gateway name before changing the main gateway.")
        }
        var previous = launchSettings
        previous.connectsAlongside = true
        main.connectsAlongside = nil
        try writeConnections(replacing(main, in: replacing(previous, in: connections)), main: main)
    }

    private func savedForManagement(_ draft: GatewayConnectionSettings) throws -> GatewayConnectionSettings {
        guard !isSaving else { throw GatewayConnectionError.unavailable("Another connection is being saved.") }
        guard !environmentOverride else {
            throw GatewayConnectionError.unavailable("The gateway connection is controlled by startup settings.")
        }
        guard ![launchSettings.id, selected.id].contains(draft.id) else {
            throw GatewayConnectionError.unavailable("Choose another main gateway before changing this one.")
        }
        guard let saved = connections.first(where: { $0.id == draft.id }), saved == draft else {
            throw GatewayConnectionError.unavailable("Save the connection first.")
        }
        return try saved.validated()
    }

    private func persist(_ draft: GatewayConnectionSettings, token: String, target: SaveTarget) async throws
        -> GatewayConnectionSettings
    {
        guard !isSaving else { throw GatewayConnectionError.unavailable("Another connection is being saved.") }
        guard !environmentOverride else {
            throw GatewayConnectionError.unavailable(
                "The gateway connection is controlled by startup environment settings.")
        }
        isSaving = true
        defer { isSaving = false }
        var settings = try draft.validated()
        var local: GatewayConnectionSettings?
        if target != .main {
            let existing = connections.first { $0.id == settings.id }
            guard settings.mode.supportsAlongside || (target == .alongside && existing?.mode == .local) else {
                throw GatewayConnectionError.unavailable("Choose Remote URL, SSH, or Hermes Cloud.")
            }
            let endpoint = settings.endpoint
            let mainGateways = target == .alongside ? [launchSettings, selected] : []
            if mainGateways.contains(where: { $0.endpoint == endpoint }) {
                throw GatewayConnectionError.unavailable(
                    "This is already your main gateway. To keep it when using Local, choose Use Local and keep this gateway."
                )
            }
            guard !connections.contains(where: { $0.id != settings.id && $0.endpoint == endpoint }) else {
                throw GatewayConnectionError.unavailable(
                    "That gateway is already saved. Select it to edit the connection.")
            }
            try validateAdditional(settings, mainGateways: mainGateways)
            // Replacing an SSH key must not reuse the old bridge's ownership
            // while it is still shutting down its remote process.
            if (target == .alongside && (settings.id == launchSettings.id || settings.id == selected.id))
                || existing.map({
                    $0.endpoint != endpoint || (settings.mode == .ssh && !$0.usesSameTransport(as: settings))
                }) == true
            {
                settings.id = UUID().uuidString
            }
            // Editing saved settings must not activate an intentionally inactive connection.
            settings.connectsAlongside = target == .alongside ? existing?.connectsAlongside ?? true : true
            if target == .localAndAlongside {
                var main = connections.first { $0.mode == .local } ?? GatewayConnectionSettings()
                main.connectsAlongside = nil
                let gatewayNames = connections.filter { $0.connectsAlongside == true }.map(\.name) + [settings.name]
                var suffix = 2
                while gatewayNames.contains(where: { $0.caseInsensitiveCompare(main.name) == .orderedSame }) {
                    main.name = "Local \(suffix)"
                    suffix += 1
                }
                local = main
            }
        } else {
            settings.connectsAlongside = nil
        }
        let resolvedToken =
            if settings.mode == .remote && settings.authentication == .token {
                try await self.token(for: settings, draft: token)
            } else { nil as String? }
        if settings.mode == .ssh || (target == .alongside && !connections.contains(where: { $0.id == draft.id })) {
            try await registerNewGateway?(settings, resolvedToken)
        }
        if let resolvedToken { try await writeToken(settings.remoteURL, resolvedToken) }
        var saved = connections
        if let index = saved.firstIndex(where: { $0.id == draft.id }),
            settings.id == draft.id || saved[index].connectsAlongside != nil || target == .localAndAlongside
        {
            saved[index] = settings
        } else {
            saved.append(settings)
        }
        if let local {
            if let index = saved.firstIndex(where: { $0.id == local.id }) {
                saved[index] = local
            } else {
                saved.append(local)
            }
        }
        try writeConnections(saved, main: target == .main ? settings : local)
        if target == .alongside, settings.mode == .remote, let url = URL(string: settings.remoteURL), !token.isEmpty {
            NotificationCenter.default.post(name: .hermGatewayAuthenticationChanged, object: url)
        }
        return settings
    }

    private func validateAdditional(_ settings: GatewayConnectionSettings, mainGateways: [GatewayConnectionSettings])
        throws
    {
        let others = mainGateways + connections.filter { $0.id != settings.id && $0.connectsAlongside == true }
        guard !others.contains(where: { $0.endpoint == settings.endpoint }) else {
            throw GatewayConnectionError.unavailable("This gateway is already in use.")
        }
        guard !others.contains(where: { $0.name.caseInsensitiveCompare(settings.name) == .orderedSame }) else {
            throw GatewayConnectionError.unavailable("Enter a unique gateway name.")
        }
    }

    private func replacing(_ settings: GatewayConnectionSettings, in saved: [GatewayConnectionSettings])
        -> [GatewayConnectionSettings]
    {
        saved.contains(where: { $0.id == settings.id })
            ? saved.map { $0.id == settings.id ? settings : $0 }
            : saved + [settings]
    }

    private func writeConnections(_ saved: [GatewayConnectionSettings], main: GatewayConnectionSettings? = nil) throws {
        let data = try JSONEncoder().encode(saved)
        let mainData = try main.map { try JSONEncoder().encode($0) }
        defaults.set(data, forKey: Self.connectionsKey)
        if let main, let mainData {
            defaults.set(mainData, forKey: Self.settingsKey)
            selected = main
        }
        connections = saved
        error = nil
    }

    func remove(_ settings: GatewayConnectionSettings) throws {
        guard !isSaving else { throw GatewayConnectionError.unavailable("A connection is being saved.") }
        let saved = connections.filter { $0.id != settings.id }
        defaults.set(try JSONEncoder().encode(saved), forKey: Self.connectionsKey)
        connections = saved
    }
}
