import Darwin
import Foundation

/// Every request uses a fresh purpose-bound grant, never the WebSocket or browser credential.
enum HermesNativeHTTPRead {
    static func scope(_ method: String, url: URL, body: [String: Any]) throws -> (String, String?) {
        let selectors = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var profiles = Set(
            selectors.filter { ["profile", "recents_profile"].contains($0.name) }.map { $0.value ?? "" })
        if let selector = body["profile"] {
            guard let name = selector as? String else { throw HermesLocalProcessError.unavailable }
            profiles.insert(name)
        }
        let path = url.path
        var purpose = "native-http"
        if method == "POST", path == "/api/profiles" {
            guard profiles.isEmpty else { throw HermesLocalProcessError.unavailable }
            purpose = "native-profile-create"
        } else if path.hasPrefix("/api/profiles/") {
            let suffix = String(path.dropFirst("/api/profiles/".count))
            switch (method, suffix) {
            case ("GET", "sessions"), ("GET", "sessions/sidebar"), ("GET", "projects/tree"), ("GET", "active"),
                ("POST", "sessions/pull-requests"), ("POST", "import"), ("POST", "active"):
                break
            default:
                guard let profile = suffix.split(separator: "/").first else {
                    throw HermesLocalProcessError.unavailable
                }
                profiles.insert(String(profile))
                if method == "PATCH" || method == "DELETE", suffix == profile { purpose = "native-profile-registry" }
            }
        }
        guard profiles.count <= 1 else { throw HermesLocalProcessError.unavailable }
        guard let name = profiles.first, name != "all" else { return (purpose, nil) }
        guard name.range(of: #"\A[a-z0-9][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil else {
            throw HermesLocalProcessError.unavailable
        }
        return (purpose, name)
    }

    private struct Hello: Decodable {
        let type: String
        let `protocol`: Int
        let endpoint: HermesLocalGatewayAttach.Endpoint
    }

    private struct Reply: Decodable {
        let id: Int
        let ok: Bool
        let ticket: String?
    }

    /// The CLI stays open for the connection. Each request still gets its own
    /// ticket, without launching a Python process for every sidebar or history read.
    @MainActor final class TicketBroker {
        private struct Pending {
            let continuation: CheckedContinuation<String, Error>
            let deadline: Task<Void, Never>
        }

        private let cli: HermesLocalGatewayAttach.CLI
        private let endpoint: HermesLocalGatewayAttach.Endpoint
        private var process: Process?
        private var input: FileHandle?
        private var output: FileHandle?
        private var generation = UUID()
        private var buffer = Data()
        private var verified = false
        private var nextID = 0
        private var pending: [Int: Pending] = [:]

        init(cli: HermesLocalGatewayAttach.CLI, endpoint: HermesLocalGatewayAttach.Endpoint) {
            self.cli = cli
            self.endpoint = endpoint
        }

        deinit {
            output?.readabilityHandler = nil
            try? input?.close()
            if process?.isRunning == true { process?.terminate() }
        }

        func ticket(routeProfile: String? = nil, purpose: String = "native-http") async throws -> String {
            try Task.checkCancellation()
            // Bound pending lines even when several chat and sidebar reads arrive together.
            guard pending.count < 32 else { throw HermesLocalProcessError.limit }
            if process == nil { try start() }
            guard let input else { throw HermesLocalProcessError.unavailable }
            nextID += 1
            let id = nextID
            var frame: [String: Any] = ["id": id, "purpose": purpose]
            if let routeProfile { frame["profile"] = routeProfile }
            var data = try JSONSerialization.data(withJSONObject: frame)
            data.append(10)
            guard data.count <= 512 else { throw HermesLocalProcessError.limit }
            let result: String = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let deadline = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .seconds(6)) } catch { return }
                        guard let self, self.pending[id] != nil else { return }
                        self.close()
                    }
                    pending[id] = Pending(continuation: continuation, deadline: deadline)
                    do { try input.write(contentsOf: data) } catch { close() }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.finish(id, with: .failure(CancellationError())) }
            }
            try Task.checkCancellation()
            return result
        }

        private func start() throws {
            let process = Process()
            let incoming = Pipe()
            let outgoing = Pipe()
            let writer = incoming.fileHandleForWriting
            let descriptor = writer.fileDescriptor
            guard fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
                throw HermesLocalProcessError.unavailable
            }
            process.executableURL = URL(fileURLWithPath: cli.executable)
            process.arguments = (cli.profile.map { ["-p", $0] } ?? []) + ["gateway", "tickets", "--serve", "--json"]
            process.environment = cli.environment
            process.standardInput = incoming
            process.standardOutput = outgoing
            process.standardError = FileHandle.nullDevice
            try process.run()
            self.process = process
            input = writer
            output = outgoing.fileHandleForReading
            let generation = self.generation
            output?.readabilityHandler = { [weak self] reader in
                let bytes = reader.availableData
                if bytes.isEmpty { reader.readabilityHandler = nil }
                DispatchQueue.main.async { [weak self] in self?.receive(bytes, generation: generation) }
            }
        }

        private func receive(_ bytes: Data, generation: UUID) {
            guard self.generation == generation else { return }
            guard !bytes.isEmpty, buffer.count + bytes.count <= 256 * 1_024 else {
                close()
                return
            }
            buffer.append(bytes)
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                if !verified {
                    guard let hello = try? JSONDecoder().decode(Hello.self, from: line),
                        hello.type == "hello", hello.protocol == 1, hello.endpoint.isCoherent, endpoint.isCoherent,
                        hello.endpoint.apiOrigin == endpoint.apiOrigin,
                        hello.endpoint.controlHome == endpoint.controlHome, hello.endpoint.codeSHA == endpoint.codeSHA,
                        hello.endpoint.profileID.utf8.elementsEqual(endpoint.profileID.utf8),
                        hello.endpoint.instanceID.utf8.elementsEqual(endpoint.instanceID.utf8),
                        hello.endpoint.authorityEpoch == endpoint.authorityEpoch
                    else {
                        close()
                        return
                    }
                    verified = true
                    continue
                }
                guard let reply = try? JSONDecoder().decode(Reply.self, from: line) else {
                    close()
                    return
                }
                if reply.ok, let ticket = reply.ticket, !ticket.isEmpty,
                    ticket.utf8.allSatisfy({ (33...126).contains($0) })
                {
                    finish(reply.id, with: .success(ticket))
                } else {
                    finish(reply.id, with: .failure(HermesLocalProcessError.unavailable))
                }
            }
        }

        private func finish(_ id: Int, with result: Result<String, Error>) {
            guard let request = pending.removeValue(forKey: id) else { return }
            request.deadline.cancel()
            request.continuation.resume(with: result)
        }

        func close() {
            generation = UUID()
            verified = false
            buffer.removeAll()
            output?.readabilityHandler = nil
            try? input?.close()
            if process?.isRunning == true { process?.terminate() }
            process = nil
            input = nil
            output = nil
            for id in Array(pending.keys) { finish(id, with: .failure(HermesLocalProcessError.unavailable)) }
        }
    }
}
