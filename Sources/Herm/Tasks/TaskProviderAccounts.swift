import Foundation

struct TaskProviderCredentialStore: Sendable {
    let read: @Sendable (String, Bool) async throws -> String?
    let write: @Sendable (String, String, Bool) async throws -> Void
    let remove: @Sendable (String) async throws -> Void

    static let keychain: Self = {
        let service = "io.github.chryzxc.Herm.task-sources"
        return Self(
            read: { try await HermKeychain.read(service: service, account: $0, allowInteraction: $1) },
            write: { try await HermKeychain.write(service: service, account: $0, value: $1, allowInteraction: $2) },
            remove: { try await HermKeychain.remove(service: service, account: $0) })
    }()
}

struct TaskProviderSnapshot {
    var connected = false
    var state: TaskSourceModel.LoadState = .idle
    var items: [TaskSourceItem] = []
    var checkedAt: Date?
    var requiresKeychainAccess = false
}

struct TaskProviderManualDetails: Sendable {
    let email: String
    let jiraSites: [TaskProviderCredential.JiraSite]
    var sessionOnly = false
}

extension TaskSourceModel {
    static let externalSources: [TaskSourceKind] = [.jira, .asana, .clickUp, .gitlab]

    var externalItems: [TaskSourceItem] {
        Self.externalSources.flatMap { providers[$0]?.items ?? [] }
    }

    var hasExternalAccounts: Bool {
        providers.values.contains { $0.connected || $0.state == .loading || $0.state.isFailure }
    }

    func refreshProviders(force: Bool) {
        for source in Self.externalSources {
            if !force, let checkedAt = providers[source]?.checkedAt, Date().timeIntervalSince(checkedAt) < 300 {
                continue
            }
            refreshProvider(source, allowInteraction: false)
        }
    }

    func allowProviderKeychainAccess(_ source: TaskSourceKind) {
        guard providers[source]?.requiresKeychainAccess == true else { return }
        refreshProvider(source, allowInteraction: true)
    }

    private func refreshProvider(_ source: TaskSourceKind, allowInteraction: Bool) {
        runProviderRequest(source) { key, token, previous in
            var previous = previous
            do {
                let credentialFromStore: TaskProviderCredential?
                if let session = self.sessionProviderCredentials[key] {
                    credentialFromStore = session
                } else if let stored = try await self.providerCredentials.read(key, allowInteraction) {
                    credentialFromStore = try JSONDecoder().decode(TaskProviderCredential.self, from: Data(stored.utf8))
                } else {
                    credentialFromStore = nil
                }
                guard var credential = credentialFromStore else {
                    guard self.generation == token else { return }
                    self.providers[source] = TaskProviderSnapshot(checkedAt: Date())
                    return
                }
                previous.connected = true
                guard self.generation == token else { return }
                self.providers[source]?.connected = true
                if let grant = credential.oauth, grant.needsRefresh {
                    guard let broker = self.providerOAuth, credential.brokerOrigin == broker.origin,
                        let ticket = grant.refreshTicket
                    else { throw TaskProviderOAuthError.expired }
                    credential.oauth = try await broker.refresh(source, ticket: ticket)
                    // The provider may have rotated the refresh token even if the next read fails.
                    try await self.saveProviderCredential(credential, key: key, allowInteraction: allowInteraction)
                }
                let result = try await self.providerReader.read(source, credential: credential)
                self.publishProvider(result, source: source, token: token)
            } catch {
                self.publishProviderFailure(error, source: source, token: token, previous: previous)
            }
        }
    }

    func signInToProvider(_ source: TaskSourceKind) {
        guard let broker = providerOAuth, Self.externalSources.contains(source),
            providerRequests[source] == nil, scope?.credentialNamespace != nil
        else { return }
        browserSignIns.insert(source)
        runProviderRequest(source) { key, token, previous in
            defer { if self.generation == token { self.browserSignIns.remove(source) } }
            do {
                let grant = try await broker.authorize(source, open: TaskProviderOAuth.openInBrowser)
                let credential = TaskProviderCredential(
                    site: "", email: "", token: "", oauth: grant, brokerOrigin: broker.origin)
                let result = try await self.providerReader.read(source, credential: credential)
                try Task.checkCancellation()
                try await self.saveProviderCredential(credential, key: key)
                self.publishProvider(result, source: source, token: token)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    if self.generation == token { self.providers[source] = previous }
                } else {
                    self.publishProviderFailure(error, source: source, token: token, previous: previous)
                }
            }
        }
    }

    func cancelProviderSignIn(_ source: TaskSourceKind) {
        if browserSignIns.contains(source) { providerRequests[source]?.cancel() }
    }

    func manualProviderDetails(_ source: TaskSourceKind, namespace: String) async throws -> TaskProviderManualDetails? {
        guard scope?.credentialNamespace == namespace else { return nil }
        let key = Self.providerKey(source, namespace: namespace)
        let saved = try await manualCredential(for: key)
        guard scope?.credentialNamespace == namespace, let saved else { return nil }
        return TaskProviderManualDetails(
            email: saved.email, jiraSites: saved.configuredJiraSites,
            sessionOnly: sessionProviderCredentials[key] != nil)
    }

    func connectProvider(
        _ source: TaskSourceKind, credential: TaskProviderCredential, keepSavedToken: Bool = false,
        sessionOnly: Bool = false
    ) {
        guard Self.externalSources.contains(source), keepSavedToken || !credential.token.isEmpty,
            credential.token.utf8.count <= 4096,
            !credential.token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            source != .jira
                || (credential.resolvedJiraSites != nil && credential.email.contains("@")
                    && !credential.email.contains(":")
                    && !credential.email.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }))
        else {
            publishProviderFailure(
                TaskProviderReadError.invalidAccount, source: source, token: generation,
                previous: providers[source] ?? .init())
            return
        }
        runProviderRequest(source) { key, token, previous in
            do {
                var credential = credential
                if credential.token.isEmpty {
                    guard let saved = try await self.manualCredential(for: key) else {
                        throw TaskProviderReadError.invalidAccount
                    }
                    credential.token = saved.token
                }
                try Task.checkCancellation()
                let result = try await self.providerReader.read(source, credential: credential)
                try Task.checkCancellation()
                if sessionOnly {
                    guard self.generation == token else { return }
                    self.sessionProviderCredentials[key] = credential
                } else {
                    try await self.saveProviderCredential(credential, key: key)
                }
                self.publishProvider(result, source: source, token: token)
            } catch {
                self.publishProviderFailure(error, source: source, token: token, previous: previous)
            }
        }
    }

    private func manualCredential(for key: String) async throws -> TaskProviderCredential? {
        if let session = sessionProviderCredentials[key] { return session }
        guard let stored = try await providerCredentials.read(key, false) else { return nil }
        let credential = try JSONDecoder().decode(TaskProviderCredential.self, from: Data(stored.utf8))
        return credential.oauth == nil && !credential.token.isEmpty ? credential : nil
    }

    private static func providerKey(_ source: TaskSourceKind, namespace: String) -> String {
        source.rawValue + ":" + namespace
    }

    private func saveProviderCredential(
        _ credential: TaskProviderCredential, key: String, allowInteraction: Bool = true
    ) async throws {
        let stored = String(decoding: try JSONEncoder().encode(credential), as: UTF8.self)
        try await providerCredentials.write(key, stored, allowInteraction)
        sessionProviderCredentials[key] = nil
    }

    func disconnectProvider(_ source: TaskSourceKind) {
        runProviderRequest(source) { key, token, previous in
            do {
                // A session token can shadow an older saved credential for this same account.
                try await self.providerCredentials.remove(key)
                self.sessionProviderCredentials[key] = nil
                guard self.generation == token else { return }
                self.providers[source] = TaskProviderSnapshot(checkedAt: Date())
            } catch {
                guard self.generation == token else { return }
                var failed = previous
                failed.state = .failed(
                    message: "Couldn’t remove \(source.title)’s saved credential. Try Disconnect again.",
                    stale: !previous.items.isEmpty)
                failed.checkedAt = Date()
                self.providers[source] = failed
            }
        }
    }

    private func runProviderRequest(
        _ source: TaskSourceKind, operation: @escaping @MainActor (String, UUID, TaskProviderSnapshot) async -> Void
    ) {
        guard let namespace = scope?.credentialNamespace, providerRequests[source] == nil else { return }
        let token = generation
        let key = Self.providerKey(source, namespace: namespace)
        let previous = providers[source] ?? TaskProviderSnapshot()
        providers[source] = TaskProviderSnapshot(
            connected: previous.connected, state: .loading, items: previous.items, checkedAt: previous.checkedAt)
        providerRequests[source] = Task {
            defer { if generation == token { providerRequests[source] = nil } }
            guard generation == token else { return }
            await operation(key, token, previous)
        }
    }

    private func publishProvider(_ result: TaskProviderReader.Result, source: TaskSourceKind, token: UUID) {
        guard generation == token else { return }
        providers[source] = TaskProviderSnapshot(
            connected: true,
            state: result.partial
                ? .failed(message: "Some results from \(source.title) may be missing.", stale: false) : .loaded,
            items: TaskSourcePresentation.merge([result.items]), checkedAt: Date())
    }

    private func publishProviderFailure(
        _ error: Error, source: TaskSourceKind, token: UUID, previous: TaskProviderSnapshot
    ) {
        guard generation == token, !(error is CancellationError) else { return }
        let message: String
        let requiresKeychainAccess = HermKeychain.requiresUserAccess(error)
        if requiresKeychainAccess {
            message =
                "\(source.title)’s saved token is locked. Use a session token or allow Keychain access in Sources."
        } else if let oauthError = error as? TaskProviderOAuthError {
            message =
                switch oauthError {
                case .expired: "Sign in to \(source.title) again."
                case .incomplete: "Couldn’t complete \(source.title) sign-in."
                case .unavailable: "Browser sign-in for \(source.title) is unavailable. You can use an API token."
                }
        } else {
            message =
                switch error as? TaskProviderReadError {
                case .invalidAccount: "Check the account details and enter a valid token."
                case .unauthorized: "\(source.title) rejected the credentials. Check the token and its permissions."
                default: "Couldn’t read \(source.title). Try refreshing."
                }
        }
        providers[source] = TaskProviderSnapshot(
            connected: previous.connected, state: .failed(message: message, stale: !previous.items.isEmpty),
            items: previous.items, checkedAt: Date(), requiresKeychainAccess: requiresKeychainAccess)
    }
}

extension TaskSourceModel.LoadState {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
