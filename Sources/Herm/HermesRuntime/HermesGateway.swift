import Combine
import Foundation
import os

@MainActor
final class HermesConnectionGate {
    private var inFlight: Task<Void, Error>?
    private var generation: UInt64 = 0

    func perform(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        if let inFlight {
            try await inFlight.value
            return
        }

        let task = Task { @MainActor in
            try await operation()
        }
        let current = generation
        inFlight = task
        defer {
            if current == generation { inFlight = nil }
        }
        try await task.value
    }

    func cancel() {
        generation &+= 1
        inFlight?.cancel()
        inFlight = nil
    }
}

@MainActor
final class HermesGateway: NSObject {
    enum GatewayError: LocalizedError {
        case backendUnavailable, malformedResponse, disconnected
        case imageAttachFailed(String)
        case httpError(Int)
        case httpRefused(Int, String)
        var errorDescription: String? {
            switch self {
            case .backendUnavailable: "Hermes could not start its local backend."
            case .malformedResponse: "Hermes returned an unreadable response."
            case .disconnected: "The connection to Hermes was lost."
            case .imageAttachFailed(let message): message
            case .httpError(let statusCode): "Hermes returned HTTP status \(statusCode)."
            case .httpRefused(_, let detail): detail
            }
        }
    }

    static func promptRefusalRequiresResume(_ error: NSError) -> Bool {
        guard error.domain == "Hermes", error.userInfo["HermesRPCCode"] as? Int == 4001 else { return false }
        let reason = error.userInfo["HermesReason"] as? String
        return (reason == nil && error.localizedDescription == "session not found")
            || (reason == "permission_denied" && error.userInfo["HermesRefusalField"] as? String == "subscription"
                && error.userInfo["HermesRefusalDetail"] as? String == "resume required")
    }

    var onEvent: ((String, [String: Any]) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?
    /// Why the last connection attempt or live socket failed; cleared once
    /// Hermes answers a ping. Already scrubbed for display.
    private(set) var lastFailure: String?
    private(set) var isStartingLocalGateway = false
    private let workingDirectory: URL?
    private let connectionSettings: GatewayConnectionSettings
    private let connectionSettingsError: String?
    private var baseURL: URL?
    let screenEvents = PassthroughSubject<[String: Any], Never>()
    let screenDisconnected = PassthroughSubject<Void, Never>()
    let computerAccess = ComputerAccess()
    var desktopBase: URL? {
        guard hasEstablishedSocket, let baseURL,
            (try? DisplayLink.url(baseURL, ticket: "check")) != nil
        else { return nil }
        return baseURL
    }
    func displayURL(ticket: String) async throws -> URL {
        guard let base = desktopBase else { throw URLError(.notConnectedToInternet) }
        if let sshRelay { return try await sshRelay.displayURL(ticket: ticket) }
        return try DisplayLink.url(base, ticket: ticket)
    }
    private var sshRelay: HermesGatewayRegistry.Relay?
    private var backend: Process?
    private var urlSession: URLSession?
    private var socket: URLSessionWebSocketTask? {
        didSet {
            if oldValue !== socket {
                connectionIdentity = UUID()
                computerAccess.reset()
                screenDisconnected.send(())
            }
        }
    }
    private var hasEstablishedSocket: Bool { socket != nil && (nativeAttempt == nil || nativeVerified) }
    private(set) var connectionIdentity = UUID()
    var prepareBrowserForPrompt: ((String?, UUID, Bool) async -> (AgentBrowser, UUID)?)?
    private var port: Int?
    private var token = ""
    private var nextID = 0
    // Internal for response-path tests without opening a socket or launching Hermes.
    var pending: [Int: CheckedContinuation<HermesGatewayResponse, Error>] = [:]
    var timeoutTasks: [Int: Task<Void, Never>] = [:]
    private var reconnectTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var uploadsInFlight = 0
    /// The socket whose last ping got a pong; only then is Hermes "connected".
    private var liveSocket: URLSessionWebSocketTask?
    private var backendStartWaiters: [CheckedContinuation<Void, Error>] = []
    private var hasShutDown = false
    private let connectionGate = HermesConnectionGate()
    struct NativeStaging {
        let profile: String
        let expectedProfileAuthority: HermesLocalGatewayAttach.ExpectedProfileAuthority
        let discover: @MainActor () async throws -> (Int32, Data)
        let onLegacyStart: @MainActor () -> Void
        var httpTicket: (@MainActor (String, HermesLocalGatewayAttach.Endpoint, String?) async throws -> String)?
    }
    private let nativeStaging: NativeStaging?
    private let localCLI: HermesLocalGatewayAttach.CLI?
    private var attachedCLI: HermesLocalGatewayAttach.CLI?
    private var nativeTicketBroker: HermesNativeHTTPRead.TicketBroker?
    /// Checked once per connection: discovery starts two Hermes processes per profile, and the
    /// sidebar asks for every profile on each refresh. The owner still checks each request.
    private var nativeSiblingScopes: [String: HermesLocalGatewayAttach.Endpoint] = [:]
    private var nativeSiblingDiscoveries: [String: Task<HermesLocalGatewayAttach.Endpoint, Error>] = [:]
    private var requiresNativeReconnect = false
    private let legacyLaunchInterceptor: (@MainActor () throws -> Void)?
    struct NativeOwnerIdentity {
        let endpoint: HermesLocalGatewayAttach.Endpoint
        let profileID: String
        let instanceID: String
        let authorityEpoch: Int
        let generation: UInt64
    }

    private(set) var nativeIdentity: NativeOwnerIdentity?
    var nativeVerified: Bool { nativeIdentity != nil }
    private var nativeAttempt: UInt64?
    private var nativeChatSubscriptions: [ProfileScopedID: String] = [:]
    private struct EditReceipt {
        let id: String
        let signature: Data
        let instance: String
        let revision: Int
        let generation: Int
    }
    private var pendingEdits: [ProfileScopedID: EditReceipt] = [:]
    private var editing = Set<ProfileScopedID>()
    private var attemptedPromptReplies = Set<[String]>()
    private var nativeGeneration: UInt64 = 0
    private var nativeLifecycle = UUID()
    private var nativeOpen: CheckedContinuation<Void, Error>?
    private static let maximumBackendOutputLength = 32_768
    /// `URLSessionWebSocketTask` rejects frames over 1 MiB by default and
    /// fails the receive, which tears down the socket. A cold
    /// `session.resume` returns the whole display transcript in one frame, so
    /// long sessions (thousands of messages) exceeded that and surfaced as
    /// "The connection to Hermes was lost." Hermes itself accepts frames up
    /// to 16 MiB for attachments; allow comfortably more than that inbound.
    static let maximumWebSocketMessageSize = 256 * 1024 * 1024

    init(
        workingDirectory: URL? = nil, connectionSettings: GatewayConnectionSettings? = nil, sessionToken: String? = nil,
        nativeStaging: NativeStaging? = nil, localCLI: HermesLocalGatewayAttach.CLI? = nil,
        legacyLaunchInterceptor: (@MainActor () throws -> Void)? = nil
    ) {
        self.workingDirectory = workingDirectory
        self.connectionSettings = connectionSettings ?? GatewayConnectionStore.shared.launchSettings
        self.connectionSettingsError = connectionSettings == nil ? GatewayConnectionStore.shared.error : nil
        self.token = sessionToken ?? (connectionSettings == nil ? GatewayConnectionStore.shared.launchToken : nil) ?? ""
        self.nativeStaging = nativeStaging
        self.localCLI = localCLI
        self.legacyLaunchInterceptor = legacyLaunchInterceptor
        super.init()
    }

    deinit {
        socket?.cancel(with: .goingAway, reason: nil)
        urlSession?.invalidateAndCancel()
        backend?.terminate()
        for waiter in backendStartWaiters { waiter.resume(throwing: GatewayError.disconnected) }
        backendStartWaiters.removeAll()
        for task in timeoutTasks.values { task.cancel() }
    }

    func connect() async throws {
        guard !hasShutDown else { throw GatewayError.disconnected }
        let lifecycle = nativeLifecycle
        if hasEstablishedSocket {
            try requireNetworkPath()
            DebugLog.write("connect: socket already exists")
            return
        }
        do {
            try await connectionGate.perform { [weak self] in
                guard let self else { throw GatewayError.disconnected }
                guard self.socket == nil else { return }
                try await self.establishConnection()
            }
            guard lifecycle == nativeLifecycle else { throw GatewayError.disconnected }
        } catch {
            if !(error is CancellationError), lifecycle == nativeLifecycle {
                isStartingLocalGateway = (error as? GatewayConnectionError) == .starting
                lastFailure = HermesDiagnosticsService.safeSummary(error.localizedDescription)
                onConnectionChange?(false)
                // Remote gateways retry initial failures. Local discovery schedules
                // retries when Hermes reports that an owner is starting.
                if !isLocal, reconnectTask == nil { scheduleReconnect() }
            }
            throw error
        }
    }

    /// Hermes runs on this Mac, so it can use Herm's bundled plugins and local devices.
    var isLocal: Bool { connectionSettings.mode == .local }

    /// Where Herm reaches Hermes Agent, without URLs or credentials.
    var endpointDescription: String {
        switch connectionSettings.mode {
        case .local: port.map { "Local backend · port \($0)" } ?? "Local backend"
        case .remote: "Remote · \(connectionSettings.name)"
        case .cloud: "Cloud · \(connectionSettings.name)"
        case .ssh: "SSH · \(connectionSettings.name)"
        }
    }

    private func requireNetworkPath() throws {
        guard !HermNetworkPath.shared.blocks(connectionSettings) else {
            throw GatewayConnectionError.unavailable("Network offline. Reconnect when a network is available.")
        }
    }

    private func establishConnection() async throws {
        let lifecycle = nativeLifecycle
        if let connectionSettingsError { throw GatewayConnectionError.unavailable(connectionSettingsError) }
        try requireNetworkPath()
        var discoveryDiagnostic: String?
        if (isLocal || nativeStaging != nil) && backend?.isRunning != true {
            guard isLocal else { throw GatewayError.backendUnavailable }
            nativeGeneration += 1
            let attempt = nativeGeneration
            nativeAttempt = attempt
            nativeIdentity = nil
            do {
                let code: Int32
                let output: Data
                var authority: HermesLocalGatewayAttach.ExpectedProfileAuthority?
                let verdict: HermesLocalGatewayAttach.Verdict
                if let staging = nativeStaging {
                    authority = staging.expectedProfileAuthority
                    (code, output) = try await staging.discover()
                    verdict = HermesLocalGatewayAttach.verdict(exitCode: code, output: output)
                } else {
                    let cli =
                        try localCLI
                        ?? .installed(
                            profile: DockModel.normalizedProfileID(
                                UserDefaults.standard.string(forKey: DockModel.selectedProfileKey)))
                    let help = try await cli.capture(["gateway", "--help"], capturesDiagnostic: true)
                    discoveryDiagnostic = help.diagnostic
                    if help.code != 0, let diagnostic = help.diagnostic {
                        throw GatewayConnectionError.unavailable(diagnostic)
                    }
                    if HermesLocalGatewayAttach.advertisesPreAttachGateway(code: help.code, help: help.data) {
                        (code, output, verdict) = (help.code, help.data, .legacyEligible)
                    } else {
                        authority = try await cli.expectedAuthority()
                        var result = try await cli.capture(
                            HermesLocalGatewayAttach.arguments(profile: nil), capturesDiagnostic: true)
                        discoveryDiagnostic = result.diagnostic ?? discoveryDiagnostic
                        var decision = HermesLocalGatewayAttach.verdict(exitCode: result.code, output: result.data)
                        if decision == .absent {
                            let attachHelp = try await cli.capture(
                                ["gateway", "attach", "--help"], capturesDiagnostic: true)
                            try Task.checkCancellation()
                            guard nativeAttempt == attempt else { throw GatewayError.disconnected }
                            switch HermesLocalGatewayAttach.advertisesStart(attachHelp) {
                            case true?:
                                result = try await cli.capture(
                                    HermesLocalGatewayAttach.startArguments, capturesDiagnostic: true, timeout: 30)
                                discoveryDiagnostic = result.diagnostic
                                let started = HermesLocalGatewayAttach.verdict(
                                    exitCode: result.code, output: result.data)
                                // The start may already have reserved the owner.
                                decision =
                                    started == .candidate || started == .starting ? started : .indeterminate
                            case false?: break
                            case nil:
                                discoveryDiagnostic = attachHelp.diagnostic ?? discoveryDiagnostic
                                decision = .indeterminate
                            }
                        }
                        (code, output, verdict) = (result.code, result.data, decision)
                    }
                    guard nativeAttempt == attempt else { throw GatewayError.disconnected }
                    attachedCLI = cli
                }
                try Task.checkCancellation()
                guard nativeAttempt == attempt else { throw GatewayError.disconnected }
                switch verdict {
                case .candidate:
                    guard let authority,
                        let grant = HermesLocalGatewayAttach.grant(
                            exitCode: code, output: output, expectedProfileAuthority: authority)
                    else { throw GatewayError.backendUnavailable }
                    requiresNativeReconnect = true
                    try await establishNative(grant, attempt: attempt)
                    if isLocal, let attachedCLI {
                        HermesBundledPlugins.refreshInstalledHerm(cli: attachedCLI, home: authority.value)
                    }
                    return
                case .absent, .legacyEligible:
                    // After attaching, an absent discovery can mean the owner is restarting.
                    // Do not switch an active native session to an unrelated legacy backend.
                    guard !requiresNativeReconnect else { throw GatewayError.disconnected }
                    nativeAttempt = nil
                    attachedCLI = nil
                    nativeStaging?.onLegacyStart()
                case .starting:
                    if reconnectTask == nil { scheduleReconnect() }
                    throw GatewayConnectionError.starting
                case .indeterminate:
                    throw GatewayError.backendUnavailable
                }
            } catch {
                abandonNative(attempt)
                throw Self.connectionFailure(error, discoveryDiagnostic: discoveryDiagnostic)
            }
        }
        DebugLog.write("connect: starting")
        do {
            try await prepareEndpoint()
        } catch {
            throw Self.connectionFailure(error, discoveryDiagnostic: discoveryDiagnostic)
        }
        guard let baseURL else { throw GatewayError.backendUnavailable }
        let request: URLRequest
        if let sshRelay {
            request = try await sshRelay.socketRequest()
        } else if usesBrowserSignIn {
            let (status, json) = try await GatewayHTTP.request(
                GatewayConnectionSettings.endpoint(baseURL, "/api/auth/ws-ticket"), method: "POST", signIn: true,
                authBase: baseURL)
            guard (200..<300).contains(status) else { throw GatewayError.httpError(status) }
            guard let ticket = json["ticket"] as? String, !ticket.isEmpty else { throw GatewayError.malformedResponse }
            request = try Self.webSocketRequest(baseURL: baseURL, credential: ticket, ticket: true)
        } else {
            request = try Self.webSocketRequest(baseURL: baseURL, credential: token)
        }
        try Task.checkCancellation()
        guard !hasShutDown, lifecycle == nativeLifecycle else { throw GatewayError.disconnected }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: GatewaySessionDelegate(), delegateQueue: nil)
        urlSession = session
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = Self.maximumWebSocketMessageSize
        socket = task
        task.resume()
        DebugLog.write("connect: WebSocket task resumed")
        receiveNext()
        startHeartbeat(task)
        // Hermes fails approval/clarify requests fast for a WebSocket client
        // that never says it answers server→client requests.
        Task { [weak self] in
            _ = try? await self?.request("client.capabilities", params: ["server_requests": true])
        }
    }

    private static func connectionFailure(_ error: Error, discoveryDiagnostic: String?) -> Error {
        guard let discoveryDiagnostic else { return error }
        if case .backendUnavailable? = error as? GatewayError {
            return GatewayConnectionError.unavailable(discoveryDiagnostic)
        }
        if error is HermesLocalProcessError {
            return GatewayConnectionError.unavailable(discoveryDiagnostic)
        }
        return error
    }

    private func establishNative(_ grant: HermesLocalGatewayAttach.Grant, attempt: UInt64) async throws {
        let delegate = GatewaySessionDelegate { [weak self] task, selected in
            Task { @MainActor in
                guard let self, self.nativeAttempt == attempt, self.socket === task else { return }
                let error: (any Error)? =
                    selected == HermesLocalGatewayAttach.protocolName ? nil : GatewayError.disconnected
                self.finishNativeOpen(error)
            }
        }
        var protocols = grant.protocols
        if let cli = attachedCLI {
            let broker = HermesNativeHTTPRead.TicketBroker(cli: cli, endpoint: grant.endpoint)
            nativeTicketBroker = broker
            let ticket = try await broker.ticket(purpose: "interactive")
            try Task.checkCancellation()
            guard nativeAttempt == attempt else { throw GatewayError.disconnected }
            protocols = [HermesLocalGatewayAttach.protocolName, "hermes-gateway-ticket." + ticket]
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.webSocketTask(with: grant.url, protocols: protocols)
        task.maximumMessageSize = Self.maximumWebSocketMessageSize
        urlSession = session
        socket = task
        let deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.nativeAttempt == attempt else { return }
            self.abandonNative(attempt)
        }
        defer { deadline.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    nativeOpen = continuation
                    task.resume()
                }
                try Task.checkCancellation()
                guard nativeAttempt == attempt, socket === task else { throw GatewayError.disconnected }
                let initial = try await task.receive()
                guard let ready = HermesGatewayResponse.decode(initial), ready.object["method"] as? String == "event",
                    let params = ready.object["params"] as? [String: Any], params["type"] as? String == "gateway.ready",
                    let payload = params["payload"] as? [String: Any], payload["session_authority"] as? Bool == true,
                    nativeAttempt == attempt, socket === task
                else { throw GatewayError.backendUnavailable }
                receiveNext()
                let response = try await send(method: "runtime.describe", params: [:])
                let data = try JSONSerialization.data(withJSONObject: response.object)
                let description = try JSONDecoder().decode(HermesLocalGatewayAttach.Description.self, from: data)
                try Task.checkCancellation()
                guard nativeAttempt == attempt, socket === task, description.matches(grant.endpoint)
                else { throw GatewayError.disconnected }
                nativeIdentity = NativeOwnerIdentity(
                    endpoint: grant.endpoint, profileID: description.profileID, instanceID: description.instanceID,
                    authorityEpoch: description.authorityEpoch, generation: attempt)
                liveSocket = task
                isStartingLocalGateway = false
                lastFailure = nil
                startHeartbeat(task)
                handle(ready)
                onConnectionChange?(true)
            } onCancel: {
                Task { @MainActor [weak self] in self?.abandonNative(attempt) }
            }
        } catch {
            abandonNative(attempt)
            throw error
        }
    }

    private func finishNativeOpen(_ error: (any Error)?) {
        guard let continuation = nativeOpen else { return }
        nativeOpen = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    private func abandonNative(_ attempt: UInt64) {
        guard nativeAttempt == attempt else { return }
        nativeAttempt = nil
        nativeIdentity = nil
        finishNativeOpen(GatewayError.disconnected)
        attachedCLI = nil
        nativeTicketBroker?.close()
        nativeTicketBroker = nil
        for discovery in nativeSiblingDiscoveries.values { discovery.cancel() }
        nativeSiblingDiscoveries.removeAll()
        nativeSiblingScopes.removeAll()
        nativeChatSubscriptions.removeAll()
        heartbeatTask?.cancel()
        heartbeatTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        liveSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        for continuation in pending.values { continuation.resume(throwing: GatewayError.disconnected) }
        pending.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
    }

    /// Hermes asks approval and clarify questions as server→client JSON-RPC
    /// requests (`{id: "srq-…", method, params}`). Project them onto the
    /// `approval.request` / `clarify.request` events the models already
    /// handle; the request id is the one `request.answer` resolves.
    static func event(forServerRequest frame: [String: Any]) -> (type: String, params: [String: Any])? {
        guard let id = frame["id"] as? String, let method = frame["method"] as? String else { return nil }
        var payload = frame["params"] as? [String: Any] ?? [:]
        let sessionID = payload["session_id"] as? String ?? ""
        switch method {
        case "approval":
            // Cancellation identifies the server request; answering identifies the tool approval.
            payload["server_request_id"] = id
        case "clarify":
            // A batch keeps `questions`; the first one also fills the single-question
            // fields for surfaces that show one question (Inbox, notifications).
            if payload["question"] == nil, let first = (payload["questions"] as? [[String: Any]])?.first {
                payload["question"] = first["question"]
                payload["choices"] = first["choices"]
                payload["multi_select"] = first["multi_select"]
            }
            payload["request_id"] = id
        case _ where HermesDesktopCardRequest.methods.contains(method):
            payload["request_id"] = id
            payload["method"] = method
            guard !sessionID.isEmpty, HermesDesktopCardRequest.parse(payload) != nil else { return nil }
            return ("desktop.card.request", ["session_id": sessionID, "payload": payload])
        case _ where ValuePrompt.methods.contains(method):
            payload["request_id"] = id
            payload["method"] = method
            return ("prompt.request", ["session_id": sessionID, "payload": payload])
        default:
            return nil
        }
        return ("\(method).request", ["session_id": sessionID, "payload": payload])
    }

    static func webSocketRequest(port: Int, token: String) -> URLRequest {
        // Hermes Agent authenticates the loopback WebSocket upgrade with its
        // per-spawn session token in the URL query. Some Hermes versions also
        // run HTTP middleware before the upgrade and require Bearer auth
        // there, while the /api/ws handler itself rejects header-only auth.
        // Supplying both forms is required for compatibility across those
        // versions.
        try! webSocketRequest(baseURL: URL(string: "http://127.0.0.1:\(port)")!, credential: token)
    }

    static func webSocketRequest(baseURL: URL, credential: String, ticket: Bool = false) throws -> URLRequest {
        guard !credential.isEmpty, !credential.contains("\r"), !credential.contains("\n") else {
            throw GatewayConnectionError.missingToken
        }
        var parts = URLComponents(
            url: try GatewayConnectionSettings.endpoint(baseURL, "/api/ws"), resolvingAgainstBaseURL: false)!
        parts.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        parts.queryItems = [URLQueryItem(name: ticket ? "ticket" : "token", value: credential)]
        // Hermes decodes queries as form data; a literal plus would become a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw GatewayError.malformedResponse }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if !ticket { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The session authority resolves renderer replies on the WebSocket that received the request.
    func answerServerRequest(id: String, result: [String: Any]) async throws {
        guard let socket, hasEstablishedSocket else { throw GatewayError.disconnected }
        try requireNetworkPath()
        let frame: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        let data = try JSONSerialization.data(withJSONObject: frame)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        guard self.socket === socket else { throw GatewayError.disconnected }
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        try await request(method, params: params, sharedBrowserTabs: [])
    }

    func isCurrentConnection(_ identity: UUID) -> Bool {
        hasEstablishedSocket && connectionIdentity == identity
    }

    func isCurrentNativeIdentity(_ identity: NativeOwnerIdentity) -> Bool {
        guard let current = nativeIdentity, socket != nil, nativeAttempt == identity.generation else { return false }
        return current.generation == identity.generation && current.authorityEpoch == identity.authorityEpoch
            && current.instanceID.utf8.elementsEqual(identity.instanceID.utf8)
            && current.profileID.utf8.elementsEqual(identity.profileID.utf8)
    }

    func request(_ method: String, params: [String: Any], sharedBrowserTabs: [ChatContext.SharedBrowserTab])
        async throws -> [String: Any]
    {
        if Task.isCancelled, !sharedBrowserTabs.isEmpty { throw PromptAdmissionError.sharedBrowserUnavailable }
        try Task.checkCancellation()
        if socket != nil { try requireNetworkPath() }
        DebugLog.write("request: \(method)")
        if socket == nil || (nativeAttempt != nil && !nativeVerified) {
            do {
                try await connect()
            } catch  where !sharedBrowserTabs.isEmpty {
                throw PromptAdmissionError.sharedBrowserUnavailable
            }
        }
        let owner = nativeIdentity
        if nativeAttempt != nil, owner == nil { throw GatewayError.backendUnavailable }
        let preparesBrowser = Self.shouldPrepareBrowser(for: method)
        let connection = connectionIdentity
        let profile = params["profile"] as? String
        var handoff: (AgentBrowser, UUID)?
        if isLocal && preparesBrowser, let prepareBrowserForPrompt {
            handoff = await prepareBrowserForPrompt(profile, connection, !sharedBrowserTabs.isEmpty)
        }
        if preparesBrowser || !sharedBrowserTabs.isEmpty {
            try Self.checkPromptAdmission(
                sharedBrowserTabs, profile: profile, handoff: handoff,
                connectionIsCurrent: owner.map { isCurrentNativeIdentity($0) } ?? isCurrentConnection(connection))
        }
        if let owner {
            do {
                return try await nativeChatRequest(
                    method,
                    params: HermesSimulatorPreference.applying(to: params, method: method, servedByPlugin: false),
                    identity: owner)
            } catch {
                // The profile may have been removed or changed owner, so its next request checks again.
                if let profile, !(error is CancellationError) { nativeSiblingScopes[profile] = nil }
                throw error
            }
        }
        let response = try await send(
            method: method,
            params: HermesSimulatorPreference.applying(to: params, method: method, includesBrowser: isLocal))
        return response.object
    }

    private func nativeChatRequest(
        _ method: String, params: [String: Any], identity: NativeOwnerIdentity
    ) async throws -> [String: Any] {
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        var params = params
        if params["profile"] == nil, ["session.create", "session.list"].contains(method), attachedCLI != nil {
            params["profile"] = attachedCLI?.profile
        }
        let profile = params["profile"] as? String
        guard params["profile"] == nil || profile != nil else { throw GatewayError.backendUnavailable }
        var profileID = identity.profileID
        // A sibling profile's authority keeps the epoch it booted with; its attach grant reports the
        // process epoch, so the two can differ (every bot chat then failed to load). Siblings are only
        // checked for a valid epoch; the owner's is fenced exactly.
        var epoch: Int? = identity.authorityEpoch
        // runtime.describe has no profile parameter. The primary owner is
        // already verified on connect, and siblings use local attach receipts.
        if method == "runtime.describe" {
            guard profile == nil || profile == (nativeStaging?.profile ?? attachedCLI?.profile) else {
                throw GatewayError.backendUnavailable
            }
            let response = try await send(method: method, params: [:])
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            return response.object
        }
        if let profile, profile != (nativeStaging?.profile ?? attachedCLI?.profile) {
            guard let cli = attachedCLI else { throw GatewayError.backendUnavailable }
            let scope = try await nativeSiblingScope(profile, cli: cli, identity: identity)
            profileID = scope.profileID
            epoch = nil
        }
        func key(_ session: String) -> ProfileScopedID { ProfileScopedID(profileID: profileID, resourceID: session) }
        if method == "approval.respond" || method == "clarify.lock"
            || (method == "request.answer" && (params["result"] as? [String: Any])?["answers"] != nil)
        {
            guard let profile, let session = params["session_id"] as? String else {
                throw GatewayError.backendUnavailable
            }
            let snapshot = try await nativeChatRequest(
                "session.resume", params: ["profile": profile, "session_id": session, "omit_messages": true],
                identity: identity)
            let reply = try HermesNativePromptRecovery.reply(
                method, params: params, snapshot: snapshot, profile: profile)
            let replyKey = [identity.instanceID] + reply.key
            guard isCurrentNativeIdentity(identity), attemptedPromptReplies.insert(replyKey).inserted else {
                throw GatewayError.backendUnavailable
            }
            defer { attemptedPromptReplies.remove(replyKey) }
            let result = try await send(method: reply.method, params: reply.params)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            return try reply.acknowledged(result.object)
        }
        // Turn controls are fenced by the running turn's generation; without it the
        // gateway refuses with `stale_generation` (Stop, steer and redirect all failed).
        if HermesNativeChatAdapter.generationFenced.contains(method), params["execution_generation"] == nil {
            guard let session = params["session_id"] as? String else { throw HermesNativeChatAdapter.Invalid.request }
            var resume: [String: Any] = ["session_id": session, "omit_messages": true]
            resume["profile"] = profile
            let snapshot = try await nativeChatRequest("session.resume", params: resume, identity: identity)
            guard let generation = snapshot["execution_generation"] as? Int else {
                throw GatewayError.malformedResponse
            }
            params["execution_generation"] = generation
        }
        if let edit = try HermesNativeChatAdapter.mutation(method, params: params) {
            guard let session = (params["session_id"] ?? params["session_key"]) as? String,
                session.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil, session != "empty"
            else { throw HermesNativeChatAdapter.Invalid.request }
            return try await nativeEdit(edit, key: key(session), profile: profile, identity: identity)
        }
        let canonical: String
        switch method {
        case "session.activate": canonical = "session.resume"
        case "session.close":
            guard let session = params["session_id"] as? String else { throw GatewayError.backendUnavailable }
            // Reconnects drop every subscription, so a missing one is already detached.
            guard let subscription = nativeChatSubscriptions[key(session)] else { return [:] }
            var detach: [String: Any] = ["session_id": session, "subscription_id": subscription]
            detach["profile"] = profile
            let result = try await send(method: "session.detach", params: detach)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            if nativeChatSubscriptions[key(session)] == subscription { nativeChatSubscriptions[key(session)] = nil }
            return result.object
        case "session.title" where params["title"] == nil: canonical = "session.info"
        case "session.usage": canonical = "session.stats"
        default: canonical = method
        }
        guard ["session.create", "session.resume", "prompt.submit"].contains(canonical) else {
            let response = try await send(method: canonical, params: params)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            if canonical == "session.interrupt" { return try HermesNativeChatAdapter.interruptResult(response.object) }
            if canonical == "session.list", params["scope"] as? String == "stored" {
                guard response.object["scope"] as? String == "stored", response.object["sessions"] is [[String: Any]],
                    response.object["next_cursor"] is NSNull || response.object["next_cursor"] is String
                else { throw GatewayError.malformedResponse }
            }
            return response.object
        }
        var wire = try HermesNativeChatAdapter.prepare(canonical, params: params)
        wire["profile"] = profile
        if canonical == "prompt.submit", attachedCLI != nil {
            let capabilities = try await send(method: "client.capabilities", params: [:])
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            wire["clarify_batch"] = capabilities.object["canonical_clarify_batch"] as? Bool == true ? true : nil
        }
        if method == "prompt.submit", let session = wire["session_id"] as? String,
            nativeChatSubscriptions[key(session)] == nil
        {
            var resume: [String: Any] = ["session_id": session, "defer_history": true, "omit_messages": true]
            resume["profile"] = profile
            let snapshot = try await send(method: "session.resume", params: resume)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            let snapshotResult = try HermesNativeChatAdapter.result(
                "session.resume", params: resume, value: snapshot.object,
                profileID: profileID, epoch: epoch)
            nativeChatSubscriptions[key(session)] = snapshotResult["subscription_id"] as? String
        }
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        let response = try await send(method: canonical, params: wire)
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        let result = try HermesNativeChatAdapter.result(
            canonical, params: wire, value: response.object,
            profileID: profileID, epoch: epoch)
        if let session = result["session_id"] as? String, let subscription = result["subscription_id"] as? String {
            nativeChatSubscriptions[key(session)] = subscription
        }
        return result
    }

    private func nativeSiblingScope(
        _ profile: String, cli: HermesLocalGatewayAttach.CLI, identity: NativeOwnerIdentity
    ) async throws -> HermesLocalGatewayAttach.Endpoint {
        if let scope = nativeSiblingScopes[profile] { return scope }
        let discovery: Task<HermesLocalGatewayAttach.Endpoint, Error>
        if let inFlight = nativeSiblingDiscoveries[profile] {
            discovery = inFlight
        } else {
            discovery = Task { try await cli.siblingEndpoint(profile, owner: identity.endpoint) }
            nativeSiblingDiscoveries[profile] = discovery
        }
        let result = await discovery.result
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        nativeSiblingDiscoveries[profile] = nil
        let scope = try result.get()
        nativeSiblingScopes[profile] = scope
        try Task.checkCancellation()
        return scope
    }

    private func nativeEdit(
        _ edit: HermesNativeChatAdapter.Mutation, key: ProfileScopedID, profile: String?, identity: NativeOwnerIdentity
    ) async throws -> [String: Any] {
        guard editing.insert(key).inserted else { throw GatewayError.backendUnavailable }
        defer { editing.remove(key) }
        let signature = try JSONSerialization.data(
            withJSONObject: [edit.operation, edit.payload], options: .sortedKeys)
        let path = "/api/sessions/" + key.resourceID
        let query =
            profile.map { "?profile=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) } ?? ""
        let receipt: EditReceipt
        // A receipt from an earlier owner instance can't be replayed; take a fresh snapshot instead.
        if let prior = pendingEdits[key], prior.signature == signature, prior.instance == identity.instanceID {
            receipt = prior
        } else {
            let data = try await nativeRequest(path + "/mutation-snapshot" + query, identity: identity, timeout: 15)
            let snapshot = try await GatewayHTTP.decodeJSON(200, data)
            guard snapshot["exists"] as? Bool == true, snapshot["session_id"] as? String == key.resourceID,
                let revision = snapshot["runtime_revision"] as? Int, revision >= 0,
                let generation = snapshot["runtime_generation"] as? Int, generation >= 0
            else { throw GatewayError.malformedResponse }
            receipt = EditReceipt(
                id: UUID().uuidString, signature: signature, instance: identity.instanceID, revision: revision,
                generation: generation)
        }
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        pendingEdits[key] = receipt
        do {
            var result: [String: Any]
            if edit.operation == "delete" {
                let target =
                    path + query + (query.isEmpty ? "?" : "&") + "request_id=\(receipt.id)"
                    + "&expected_revision=\(receipt.revision)&expected_generation=\(receipt.generation)"
                let data = try await nativeRequest(target, identity: identity, timeout: 15, method: "DELETE")
                result = try await GatewayHTTP.decodeJSON(200, data)
            } else {
                var wire: [String: Any] = [
                    "session_id": key.resourceID, "request_id": receipt.id, "expected_revision": receipt.revision,
                    "operation": edit.operation, "payload": edit.payload,
                ]
                wire["profile"] = profile
                if ["workspace", "branch", "compress"].contains(edit.operation) {
                    wire["expected_generation"] = receipt.generation
                }
                result = try await send(method: "session.mutate", params: wire).object
                if edit.operation == "compress" {
                    result = try HermesNativeChatAdapter.compressionResult(result, sessionID: key.resourceID)
                } else {
                    guard result["session_id"] as? String == key.resourceID,
                        result["operation"] as? String == edit.operation,
                        result["revision"] is Int
                    else { throw GatewayError.malformedResponse }
                }
                if edit.operation == "branch" {
                    guard let child = result["branched_session_id"] as? String, !child.isEmpty else {
                        throw GatewayError.malformedResponse
                    }
                    result["session_id"] = child
                }
            }
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            pendingEdits[key] = nil
            return result
        } catch {
            let reason = (error as NSError).userInfo["HermesReason"] as? String
            if reason == "revision_conflict" || reason == "stale_generation" { pendingEdits[key] = nil }
            if case GatewayError.httpError(409) = error { pendingEdits[key] = nil }
            throw error
        }
    }

    static func checkPromptAdmission(
        _ tabs: [ChatContext.SharedBrowserTab], profile: String?, handoff: (AgentBrowser, UUID)?,
        connectionIsCurrent: Bool
    ) throws {
        guard !Task.isCancelled, connectionIsCurrent else {
            throw tabs.isEmpty ? PromptAdmissionError.interrupted : .sharedBrowserUnavailable
        }
        guard !tabs.isEmpty else { return }
        guard let (browser, generation) = handoff, browser.profileID == profile,
            browser.admits(tabs, generation: generation)
        else { throw PromptAdmissionError.sharedBrowserUnavailable }
    }

    static func shouldPrepareBrowser(for method: String) -> Bool {
        switch method {
        case HermesFeatureIDs.ID.promptSubmit.rawValue, HermesFeatureIDs.ID.promptBackground.rawValue,
            HermesFeatureIDs.ID.promptBtw.rawValue:
            true
        default:
            false
        }
    }

    func close() {
        isStartingLocalGateway = false
        nativeLifecycle = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        connectionGate.cancel()
        if let nativeAttempt { abandonNative(nativeAttempt) }
        socket?.cancel(with: .goingAway, reason: nil)
        urlSession?.invalidateAndCancel()
        urlSession = nil
        socket = nil
        liveSocket = nil
        backend?.terminate()
        backend = nil
        port = nil
        baseURL = nil
        if sshRelay != nil {
            sshRelay = nil
            token = ""
        }
        for waiter in backendStartWaiters { waiter.resume(throwing: GatewayError.disconnected) }
        backendStartWaiters.removeAll()
        for continuation in pending.values { continuation.resume(throwing: GatewayError.disconnected) }
        pending.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        onConnectionChange?(false)
    }

    func clearStoredSessionToken() { token = "" }

    func shutdown() {
        hasShutDown = true
        close()
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        try await fetchHTTP(path, timeout: 15)
    }

    func fetchHTTP(_ path: String, timeout: TimeInterval) async throws -> [String: Any] {
        try await connect()
        if let identity = nativeIdentity {
            if let history = try HermesNativeSessionHistory(path) {
                let result = try await history.read { named in
                    guard self.isCurrentNativeIdentity(identity) else { throw CancellationError() }
                    let data = try await self.nativeRequest(named, identity: identity, timeout: timeout)
                    return try await GatewayHTTP.decodeJSON(200, data)
                }
                guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
                return result
            }
            let data = try await nativeRequest(path, identity: identity, timeout: timeout)
            let result = try await GatewayHTTP.decodeJSON(200, data)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            return result
        }
        guard nativeAttempt == nil else { throw GatewayError.backendUnavailable }
        guard let baseURL else { throw GatewayError.backendUnavailable }
        let (status, result) = try await GatewayHTTP.request(
            GatewayConnectionSettings.endpoint(baseURL, path), token: usesBrowserSignIn ? nil : token,
            signIn: usesBrowserSignIn, authBase: baseURL, timeout: timeout)
        guard (200..<300).contains(status) else { throw GatewayError.httpError(status) }
        return result
    }

    func fetchHTTPData(_ path: String, timeout: TimeInterval) async throws -> Data {
        try await connect()
        if let identity = nativeIdentity { return try await nativeRequest(path, identity: identity, timeout: timeout) }
        guard nativeAttempt == nil else { throw GatewayError.backendUnavailable }
        guard let baseURL else { throw GatewayError.backendUnavailable }
        let (status, data) = try await GatewayHTTP.requestData(
            GatewayConnectionSettings.endpoint(baseURL, path), token: usesBrowserSignIn ? nil : token,
            signIn: usesBrowserSignIn, authBase: baseURL, timeout: timeout,
            cachePolicy: path == "/api/health" ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)
        guard (200..<300).contains(status) else { throw GatewayError.httpError(status) }
        return data
    }

    func scanNativeSessionArchive(
        _ path: String, onPage: @MainActor ([[String: Any]]) async -> Void
    ) async throws -> Bool? {
        try await connect()
        guard let identity = nativeIdentity else { return nil }
        guard let history = try HermesNativeSessionHistory(path) else { throw GatewayError.malformedResponse }
        let incomplete = try await history.scanArchive { named in
            guard isCurrentNativeIdentity(identity) else { throw CancellationError() }
            let data = try await nativeRequest(named, identity: identity, timeout: 15)
            let result = try await GatewayHTTP.decodeJSON(200, data)
            guard isCurrentNativeIdentity(identity) else { throw CancellationError() }
            return result
        } onPage: { rows in
            if isCurrentNativeIdentity(identity) { await onPage(rows) }
        }
        guard isCurrentNativeIdentity(identity) else { throw CancellationError() }
        return incomplete
    }

    private func nativeRequest(
        _ path: String, identity: NativeOwnerIdentity, timeout: TimeInterval, method: String = "GET",
        body: [String: Any]? = nil
    ) async throws -> Data {
        guard isLocal,
            let base = URL(string: identity.endpoint.apiOrigin), let session = urlSession,
            path.hasPrefix("/api/"), !path.contains("#")
        else { throw GatewayError.backendUnavailable }
        let url = try GatewayConnectionSettings.endpoint(base, path)
        let (purpose, routeProfile) = try HermesNativeHTTPRead.scope(method, url: url, body: body ?? [:])
        let grant: String
        if let staging = nativeStaging, let issue = staging.httpTicket, purpose == "native-http" {
            grant = try await issue(staging.profile, identity.endpoint, routeProfile)
        } else if let broker = nativeTicketBroker {
            grant = try await broker.ticket(routeProfile: routeProfile, purpose: purpose)
        } else {
            throw GatewayError.backendUnavailable
        }
        try Task.checkCancellation()
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(grant, forHTTPHeaderField: "X-Hermes-Gateway-Ticket")
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, rawResponse) = try await session.data(for: request)
        try Task.checkCancellation()
        guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
        guard let response = rawResponse as? HTTPURLResponse else { throw GatewayError.malformedResponse }
        guard (200..<300).contains(response.statusCode) else { throw GatewayError.httpError(response.statusCode) }
        return data
    }

    /// Authenticated JSON write to the local backend. A refusal's FastAPI
    /// `detail` is surfaced verbatim so the user sees why (e.g. open parents).
    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] {
        try await sendHTTP(method, path: path, body: body, timeout: 15)
    }

    func sendHTTP(_ method: String, path: String, body: [String: Any], timeout: TimeInterval) async throws -> [String:
        Any]
    {
        try await connect()
        if let identity = nativeIdentity {
            let data = try await nativeRequest(path, identity: identity, timeout: timeout, method: method, body: body)
            let json = try await GatewayHTTP.decodeJSON(200, data)
            guard isCurrentNativeIdentity(identity) else { throw GatewayError.disconnected }
            return json
        }
        guard nativeAttempt == nil else { throw GatewayError.backendUnavailable }
        guard let baseURL else { throw GatewayError.backendUnavailable }
        let (status, json) = try await GatewayHTTP.request(
            GatewayConnectionSettings.endpoint(baseURL, path), method: method, token: usesBrowserSignIn ? nil : token,
            signIn: usesBrowserSignIn, authBase: baseURL, body: body, timeout: timeout)
        guard (200..<300).contains(status) else {
            if let detail = json["detail"] as? String, !detail.isEmpty {
                throw GatewayError.httpRefused(status, detail)
            }
            throw GatewayError.httpError(status)
        }
        return json
    }

    private var usesBrowserSignIn: Bool {
        connectionSettings.mode == .cloud
            || (connectionSettings.mode == .remote && connectionSettings.authentication == .signIn)
    }

    func hostTerminal(cwd: String, profileID: String?, closing: String? = nil) async throws -> URLSessionWebSocketTask {
        try await connect()
        guard let baseURL, let session = urlSession else { throw GatewayError.disconnected }
        let ticket = try await HermesControlRPC(client: self).gatewayHostTerminalTicket()
        try Task.checkCancellation()
        guard session === urlSession else {
            throw GatewayError.disconnected
        }
        let request = try HermesHostTerminal.request(
            baseURL: baseURL, ticket: ticket, cwd: cwd, profileID: profileID, closing: closing)
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1024 * 1024
        socket.resume()
        return socket
    }

    private func prepareEndpoint() async throws {
        guard !hasShutDown else { throw GatewayError.disconnected }
        if let connectionSettingsError { throw GatewayConnectionError.unavailable(connectionSettingsError) }
        if baseURL != nil, connectionSettings.mode != .ssh { return }
        switch connectionSettings.mode {
        case .local:
            try await startBackendIfNeeded()
            guard let port else { throw GatewayError.backendUnavailable }
            baseURL = URL(string: "http://127.0.0.1:\(port)")
        case .remote, .cloud:
            let url = try GatewayConnectionSettings.normalizedURL(connectionSettings.remoteURL)
            if !usesBrowserSignIn, token.isEmpty {
                let resolved = try await GatewayConnectionStore.shared.token(for: connectionSettings)
                try Task.checkCancellation()
                token = resolved
            }
            baseURL = url
        case .ssh:
            let lifecycle = nativeLifecycle
            let relay = try await HermesGatewayRegistry().sshRelay(for: connectionSettings)
            try Task.checkCancellation()
            guard lifecycle == nativeLifecycle else { throw GatewayError.disconnected }
            sshRelay = relay
            baseURL = relay.base
            token = relay.token
        }
    }

    func testConnection() async throws {
        _ = try await fetchHTTP("/api/status")
        guard let socket else { throw GatewayError.disconnected }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            socket.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    /// Relay delivery and compaction can wait for model work. Plugin management can resolve,
    /// install or update a catalog and needs a longer budget than ordinary control RPCs.
    static func requestTimeout(for method: String, params: [String: Any] = [:]) -> TimeInterval {
        switch method {
        case HermesFeatureIDs.ID.botRelayDeliver.rawValue, HermesFeatureIDs.ID.sessionCompress.rawValue: return 1500
        case "session.mutate" where params["operation"] as? String == "compress": return 1500
        case HermesFeatureIDs.ID.pluginsManage.rawValue:
            let action = params["action"] as? String ?? ""
            return ["install", "update", "update_all", "install_desktop"].contains(action) ? 300 : 45
        default: return isUpload(method) ? 300 : 15
        }
    }

    private static func isUpload(_ method: String) -> Bool {
        method == HermesFeatureIDs.ID.fileAttach.rawValue || method == HermesFeatureIDs.ID.imageAttachBytes.rawValue
    }

    nonisolated private static func frameText(_ body: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: body)
        guard let text = String(data: data, encoding: .utf8) else { throw GatewayError.malformedResponse }
        return text
    }

    private func send(method: String, params: [String: Any]) async throws -> HermesGatewayResponse {
        try Task.checkCancellation()
        guard let socket else { throw GatewayError.disconnected }
        let generation = nativeAttempt
        nextID += 1
        let id = nextID
        DebugLog.write("send: id=\(id) method=\(method)")
        let body: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let isUpload = Self.isUpload(method)
        if isUpload { uploadsInFlight += 1 }
        defer { if isUpload { uploadsInFlight -= 1 } }
        let text: String
        if isUpload {
            // Encoding tens of megabytes would stall the main actor.
            nonisolated(unsafe) let upload = body
            text = try await Task.detached(priority: .userInitiated) { try Self.frameText(upload) }.value
            try Task.checkCancellation()
            guard self.socket === socket, nativeAttempt == generation else { throw GatewayError.disconnected }
        } else {
            text = try Self.frameText(body)
        }
        return try await waitForResponse(
            id: id, timeout: Self.requestTimeout(for: method, params: params), nativeGeneration: generation
        ) {
            socket.send(.string(text)) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    DebugLog.write("send: id=\(id) failed: \(error.localizedDescription)")
                    guard let self, generation == nil || self.nativeAttempt == generation else { return }
                    self.failRequest(id, error: error)
                }
            }
        }
    }

    func waitForResponse(
        id: Int, timeout: TimeInterval, nativeGeneration: UInt64? = nil, transmit: () -> Void
    ) async throws -> HermesGatewayResponse {
        let response: HermesGatewayResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                timeoutTasks[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    guard let self, nativeGeneration == nil || self.nativeAttempt == nativeGeneration else { return }
                    self.failRequest(
                        id,
                        error: NSError(
                            domain: "Hermes", code: 408,
                            userInfo: [NSLocalizedDescriptionKey: "Hermes did not respond in time."]))
                }
                transmit()
            }
        } onCancel: {
            // Only the local waiter is cancelled. Hermes may still finish the RPC.
            Task { @MainActor [weak self] in
                guard let self, nativeGeneration == nil || self.nativeAttempt == nativeGeneration else { return }
                self.failRequest(id, error: CancellationError())
            }
        }
        try Task.checkCancellation()
        guard nativeGeneration == nil || nativeAttempt == nativeGeneration else { throw GatewayError.disconnected }
        return response
    }

    private func failRequest(_ id: Int, error: any Error) {
        timeoutTasks.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func sendFrame(_ frame: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: frame),
            let text = String(data: data, encoding: .utf8)
        else { return }
        socket?.send(.string(text)) { _ in }
    }

    private func receiveNext() {
        guard let current = socket else { return }
        let generation = nativeAttempt
        current.receive { [weak self] result in
            switch result {
            case .failure:
                Task { @MainActor in
                    // A closed or replaced socket's failure is not a drop.
                    guard let self, self.socket === current,
                        generation == nil || self.nativeAttempt == generation
                    else { return }
                    self.handleReceiveFailure()
                }
            case .success(let message):
                Task { [weak self] in
                    await self?.receive(message, from: current, nativeGeneration: generation)
                }
            }
        }
    }

    /// Keep decoding off-main; tests use this same incoming delivery path without a socket.
    nonisolated func receive(
        _ message: URLSessionWebSocketTask.Message,
        from current: URLSessionWebSocketTask? = nil,
        nativeGeneration: UInt64? = nil,
        jsonSerialization: JSONSerialization.Type = JSONSerialization.self
    ) async {
        let object = HermesGatewayResponse.decode(message, jsonSerialization: jsonSerialization)
        await MainActor.run {
            if let current, self.socket !== current { return }
            if let nativeGeneration, self.nativeAttempt != nativeGeneration { return }
            if let object {
                if self.nativeAttempt == nil || self.nativeVerified
                    || ((object.object["id"] as? Int).map { self.pending[$0] != nil } ?? false)
                {
                    self.handle(object)
                }
            } else {
                DebugLog.write("receive: non-JSON or binary message")
            }
            if let current, self.socket === current { self.receiveNext() }
        }
    }

    /// A resumed task is not an open socket, and a half-open one (sleep, dead
    /// SSH tunnel) never fails a receive. Report connected only after a pong,
    /// and tear the socket down when one does not arrive in time.
    private func startHeartbeat(_ current: URLSessionWebSocketTask) {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // A cancelled socket fails the pending ping, which ends the wait.
                // A ping queues behind an attachment frame, so an upload's own timeout governs until it ends.
                let deadline = Task {
                    repeat {
                        try? await Task.sleep(for: .seconds(10))
                    } while !Task.isCancelled
                        && (self?.uploadsInFlight ?? 0) > 0
                    if !Task.isCancelled { current.cancel(with: .goingAway, reason: nil) }
                }
                let alive = await withCheckedContinuation { continuation in
                    // A socket cancelled mid-ping can call this handler twice; resume once.
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    current.sendPing { error in
                        guard
                            resumed.withLock({ done in
                                defer { done = true }
                                return !done
                            })
                        else { return }
                        continuation.resume(returning: error == nil)
                    }
                }
                deadline.cancel()
                guard !Task.isCancelled, let self, self.socket === current else { return }
                guard alive else {
                    DebugLog.write("heartbeat: no pong")
                    self.handleReceiveFailure()
                    return
                }
                if self.liveSocket !== current {
                    self.liveSocket = current
                    self.isStartingLocalGateway = false
                    self.lastFailure = nil
                    self.onConnectionChange?(true)
                }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func handleReceiveFailure() {
        if let nativeAttempt {
            let wasVerified = nativeVerified
            abandonNative(nativeAttempt)
            if wasVerified {
                lastFailure = GatewayError.disconnected.localizedDescription
                scheduleReconnect()
                onConnectionChange?(false)
            }
            return
        }
        DebugLog.write("receive: WebSocket failed")
        lastFailure = GatewayError.disconnected.localizedDescription
        onConnectionChange?(false)
        socket = nil
        liveSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        for continuation in pending.values { continuation.resume(throwing: GatewayError.disconnected) }
        pending.removeAll()
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        scheduleReconnect()
    }

    func networkPathDidChange(_ status: HermNetworkPath.Status) {
        guard !hasShutDown, HermNetworkPath.requiresNetwork(connectionSettings) else { return }
        if status == .offline, socket != nil {
            handleReceiveFailure()
        } else if status == .online || status == .constrained, reconnectTask != nil, socket == nil {
            scheduleReconnect(immediately: true)
        }
    }

    /// Keep repairing dropped sockets so open conversations recover without another request.
    private func scheduleReconnect(immediately: Bool = false) {
        guard !hasShutDown else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self, connectionSettings] in
            var delay = immediately ? 0.0 : 1.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { break }
                await HermNetworkPath.shared.waitForPath(to: connectionSettings)
                guard !Task.isCancelled, let self, !self.hasEstablishedSocket else { break }
                delay = max(1, min(delay * 2, 30))
                do {
                    // If another caller is still verifying a native socket, join its attempt.
                    try await self.connect()
                    if self.hasEstablishedSocket { break }
                } catch {
                    DebugLog.write("reconnect: failed, retrying in \(Int(delay))s")
                }
            }
            // Lets a later connect failure start a fresh loop; a cancelled loop was replaced.
            if !Task.isCancelled { self?.reconnectTask = nil }
        }
    }

    func handle(_ response: HermesGatewayResponse) {
        let object = response.object
        let responseID = (object["id"] as? Int) ?? (object["id"] as? NSNumber)?.intValue
        if let id = responseID, let continuation = pending.removeValue(forKey: id) {
            DebugLog.write("receive: response id=\(id)")
            timeoutTasks.removeValue(forKey: id)?.cancel()
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                var details: [String: Any] = [NSLocalizedDescriptionKey: message]
                if let code = error["code"] as? NSNumber { details["HermesRPCCode"] = code }
                if let data = error["data"] as? [String: Any] {
                    details["HermesReason"] = data["reason"] as? String
                    details["HermesRefusalField"] = data["field"] as? String
                    details["HermesRefusalDetail"] = data["detail"] as? String
                }
                continuation.resume(
                    throwing: NSError(domain: "Hermes", code: 1, userInfo: details))
            } else {
                continuation.resume(returning: response.result)
            }
            return
        }
        if let requestID = object["id"] as? String, let method = object["method"] as? String {
            if method.hasPrefix("device.") {
                let identity = connectionIdentity
                computerAccess.receive(method, id: requestID, params: object["params"] as? [String: Any] ?? [:]) {
                    [weak self] result in
                    guard let self, self.isCurrentConnection(identity) else { return }
                    self.sendFrame(ComputerAccess.response(id: requestID, result: result))
                }
            } else if let event = Self.event(forServerRequest: object) {
                DebugLog.write("receive: server request \(method)")
                onEvent?(event.type, event.params)
            } else {
                // Unhandled requests (desktop previews, tours, …) must not park the agent until its deadline.
                sendFrame([
                    "jsonrpc": "2.0", "id": requestID,
                    "error": ["code": -32601, "message": "Herm does not handle \(method) requests"],
                ])
            }
            return
        }
        guard object["method"] as? String == "event",
            var params = object["params"] as? [String: Any],
            var type = params["type"] as? String
        else { return }
        if type == "request.cancel", let payload = params["payload"] as? [String: Any],
            let id = payload["id"] as? String
        {
            computerAccess.cancel(id)
        }
        if type == "display.lease" || type == "display.status", let payload = params["payload"] as? [String: Any] {
            screenEvents.send(payload)
        }
        // A withdrawn server request (answered elsewhere, timed out, interrupted).
        if type == "request.cancel", let payload = params["payload"] as? [String: Any],
            let method = payload["method"] as? String,
            method == "clarify" || method == "approval" || ValuePrompt.methods.contains(method)
                || HermesDesktopCardRequest.methods.contains(method)
        {
            if HermesDesktopCardRequest.methods.contains(method) {
                type = "desktop.card.expire"
            } else {
                type = ValuePrompt.methods.contains(method) ? "prompt.expire" : "\(method).expire"
            }
            params["payload"] = ["request_id": payload["id"] ?? "", "reason": payload["reason"] ?? ""]
        }
        if type == "agent.terminal.output" {
            // Herm renders none of this output, but dropped sequence numbers look like network loss.
            guard params["seq"] is NSNumber, let sessionID = params["session_id"] as? String, !sessionID.isEmpty
            else { return }
            params.removeValue(forKey: "payload")
            onEvent?(type, params)
            return
        }
        // Delta frames arrive at stream rate; logging each one would put
        // console and file I/O on the main actor for every chunk of text.
        if !HermesHighFrequencyEvent.includes(type) {
            DebugLog.write("receive: event \(type)")
        }
        onEvent?(type, params)
    }

    private func startBackendIfNeeded() async throws {
        if port != nil { return }
        try legacyLaunchInterceptor?()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            backendStartWaiters.append(continuation)
            guard backend == nil else { return }

            DebugLog.write("backend: launching hermes serve")
            token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let process = HermesBackendLaunch.process()
            let stdout = Pipe()
            let startupOutput = OSAllocatedUnfairLock(initialState: Optional(""))
            let maximumOutputLength = Self.maximumBackendOutputLength
            process.currentDirectoryURL = workingDirectory
            var environment = HermesEnvironment.processEnvironment()
                .merging(HermAgentSurfaces.startPublishing()) { _, herm in herm }
            environment["HERMES_DASHBOARD_SESSION_TOKEN"] = token
            environment["HERMES_DESKTOP"] = "1"
            process.environment = environment
            process.standardOutput = stdout
            process.standardError = stdout
            backend = process

            stdout.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
                let chunk = handle.availableData
                // At EOF the handler keeps firing with empty data; left
                // installed it spins a core until the app quits.
                guard !chunk.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                let isStarting = startupOutput.withLock { pending in
                    guard var output = pending else { return false }
                    output += String(decoding: chunk, as: UTF8.self)
                    if output.count > maximumOutputLength { output.removeFirst(output.count - maximumOutputLength) }
                    pending = output
                    return true
                }
                guard isStarting else { return }
                Task { @MainActor in
                    // Keep draining after the port is known: an unread pipe
                    // fills at 64 KB and blocks `hermes serve` on its next log write.
                    guard let self, let process, self.backend === process, self.port == nil else { return }
                    DebugLog.write("backend: output received")
                    guard let output = startupOutput.withLock({ $0 }) else { return }
                    let pattern = #"(?:HERMES_BACKEND_READY port=|listening on 127\.0\.0\.1:)(\d+)"#
                    guard
                        let match = try? NSRegularExpression(pattern: pattern).firstMatch(
                            in: output, range: NSRange(output.startIndex..., in: output)),
                        let portRange = Range(match.range(at: 1), in: output),
                        let value = Int(output[portRange])
                    else { return }
                    self.port = value
                    startupOutput.withLock { $0 = nil }
                    DebugLog.write("backend: discovered port \(value)")
                    let waiters = self.backendStartWaiters
                    self.backendStartWaiters.removeAll()
                    for waiter in waiters { waiter.resume() }
                }
            }
            process.terminationHandler = { [weak self, weak process] _ in
                Task { @MainActor in
                    guard let self, let process, self.backend === process else { return }
                    let wasReady = self.port != nil
                    self.backend = nil
                    self.port = nil
                    self.baseURL = nil
                    if wasReady { self.lastFailure = "The local Hermes backend stopped." }
                    self.onConnectionChange?(false)
                    let waiters = self.backendStartWaiters
                    self.backendStartWaiters.removeAll()
                    if !waiters.isEmpty {
                        let failure = Self.startupFailure(startupOutput.withLock { $0 ?? "" })
                        for waiter in waiters { waiter.resume(throwing: failure) }
                    }
                    guard wasReady else { return }

                    DebugLog.write("backend: process terminated unexpectedly")
                    self.socket?.cancel(with: .goingAway, reason: nil)
                    self.socket = nil
                    self.liveSocket = nil
                    self.urlSession?.invalidateAndCancel()
                    self.urlSession = nil
                    for continuation in self.pending.values { continuation.resume(throwing: GatewayError.disconnected) }
                    self.pending.removeAll()
                    for task in self.timeoutTasks.values { task.cancel() }
                    self.timeoutTasks.removeAll()
                }
            }
            do { try process.run() } catch {
                backend = nil
                let waiters = backendStartWaiters
                backendStartWaiters.removeAll()
                for waiter in waiters { waiter.resume(throwing: error) }
            }

            Task { [weak self, weak process] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, let process, self.backend === process, self.port == nil else { return }
                    DebugLog.write("backend: startup timed out")
                    self.backend?.terminate()
                    let waiters = self.backendStartWaiters
                    self.backendStartWaiters.removeAll()
                    let failure = Self.startupFailure(startupOutput.withLock { $0 ?? "" })
                    for waiter in waiters { waiter.resume(throwing: failure) }
                }
            }
        }
    }

    private static func startupFailure(_ output: String) -> Error {
        let diagnostic = HermesDiagnosticsService.safeSummary(output)
        if !diagnostic.isEmpty { return GatewayConnectionError.unavailable(diagnostic) }
        return GatewayError.backendUnavailable
    }
}
