import Darwin
import Foundation

/// Discovery alone never selects an owner or authorizes a fallback for an ambiguous failure.
enum HermesLocalGatewayAttach {
    static let protocolName = "hermes-gateway-v1"
    static let startArguments = ["gateway", "attach", "--json", "--start", "--timeout", "25"]

    struct CLI {
        let executable: String
        let environment: [String: String]
        let profile: String?

        static func installed(profile: String?) throws -> Self {
            let environment = HermesEnvironment.processEnvironment()
            guard
                let executable = environment["PATH"]?.split(separator: ":")
                    .filter({ $0.hasPrefix("/") }).map({ String($0) + "/hermes" })
                    .first(where: FileManager.default.isExecutableFile(atPath:))
            else { throw HermesLocalProcessError.unavailable }
            return Self(executable: executable, environment: environment, profile: profile)
        }

        func capture(
            _ arguments: [String], input: Data = Data(), capturesDiagnostic: Bool = false, timeout: TimeInterval = 6
        ) async throws
            -> HermesLocalProcessOutput
        {
            try await HermesLocalProcess.captureInMemory(
                executable, arguments: (profile.map { ["-p", $0] } ?? []) + arguments, timeout: timeout,
                environment: environment, input: input, capturesDiagnostic: capturesDiagnostic)
        }

        func expectedAuthority() async throws -> ExpectedProfileAuthority {
            let result = try await capture(["config", "path"], capturesDiagnostic: true)
            guard result.code == 0, var path = String(data: result.data, encoding: .utf8) else {
                if let diagnostic = result.diagnostic { throw GatewayConnectionError.unavailable(diagnostic) }
                throw HermesLocalProcessError.unavailable
            }
            if path.last == "\n" { path.removeLast() }
            return try ExpectedProfileAuthority.configDirectory(path)
        }

        func selecting(_ name: String) throws -> Self {
            guard name.range(of: #"\A[a-z0-9][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil else {
                throw HermesLocalProcessError.unavailable
            }
            return Self(executable: executable, environment: environment, profile: name)
        }

        func siblingEndpoint(_ name: String, owner: Endpoint) async throws -> Endpoint {
            let scoped = try selecting(name)
            let expected = try await scoped.expectedAuthority()
            let result = try await scoped.capture(HermesLocalGatewayAttach.arguments(profile: nil))
            guard
                let sibling = HermesLocalGatewayAttach.grant(
                    exitCode: result.code, output: result.data, expectedProfileAuthority: expected
                )?.endpoint,
                sibling.apiOrigin == owner.apiOrigin, sibling.codeSHA == owner.codeSHA,
                sibling.instanceID.utf8.elementsEqual(owner.instanceID.utf8),
                (sibling.controlHome ?? sibling.profileID).utf8.elementsEqual(
                    (owner.controlHome ?? owner.profileID).utf8)
            else { throw HermesLocalProcessError.unavailable }
            return sibling
        }
    }

    struct ExpectedProfileAuthority {
        let value: String
        init?(_ value: String) {
            guard value.hasPrefix("/"),
                !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                value.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                    !$0.isEmpty && $0 != "." && $0 != ".."
                })
            else { return nil }
            self.value = value
        }
        func matches(_ other: String) -> Bool { value.utf8.elementsEqual(other.utf8) }

        static func configDirectory(_ path: String) throws -> Self {
            let suffix = "/config.yaml"
            guard path.hasSuffix(suffix), let configured = Self(String(path.dropLast(suffix.count))) else {
                throw HermesLocalProcessError.unavailable
            }
            // The config command can report a symlink (including macOS /var);
            // the owner advertises the canonical profile directory.
            guard let canonical = configured.value.withCString({ realpath($0, nil) }) else { return configured }
            defer { free(canonical) }
            guard let decoded = String(validatingUTF8: canonical), let authority = Self(decoded) else {
                throw HermesLocalProcessError.unavailable
            }
            return authority
        }
    }

    struct Grant {
        let endpoint: Endpoint
        let url: URL
        let protocols: [String]
    }

    static func grant(exitCode: Int32, output: Data, expectedProfileAuthority: ExpectedProfileAuthority) -> Grant? {
        guard exitCode == 0, let receipt = try? JSONDecoder().decode(Receipt.self, from: output),
            receipt.state == "ready", receipt.reasonCode == nil, let endpoint = receipt.endpoint,
            endpoint.isCoherent, expectedProfileAuthority.matches(endpoint.profileID),
            let raw = try? JSONDecoder().decode(DialReceipt.self, from: output),
            raw.protocolName == protocolName, !raw.ticket.isEmpty,
            raw.ticket.utf8.allSatisfy({ byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || "!#$%&'*+-.^_`|~".utf8.contains(byte)
            }), raw.protocols == [protocolName, "hermes-gateway-ticket." + raw.ticket],
            var expected = URLComponents(string: endpoint.apiOrigin)
        else { return nil }
        if let client = raw.clientCodeSHA, let owner = endpoint.codeSHA, client != owner { return nil }
        expected.scheme = expected.scheme == "https" ? "wss" : "ws"
        expected.path = "/api/ws"
        guard let url = expected.url, raw.url == url.absoluteString else { return nil }
        return Grant(endpoint: endpoint, url: url, protocols: raw.protocols)
    }

    private struct DialReceipt: Decodable {
        let url: String
        let protocolName: String
        let protocols: [String]
        let ticket: String
        let clientCodeSHA: String?
        enum CodingKeys: String, CodingKey {
            case url, protocols, ticket
            case protocolName = "protocol"
            case clientCodeSHA = "client_code_sha"
        }
    }

    struct Description: Decodable {
        struct CreatePolicy: Decodable { let sources: [String] }
        let sessionCreate: CreatePolicy
        let profileID: String
        let instanceID: String
        let authorityEpoch: Int
        let capabilities: [String]
        enum CodingKeys: String, CodingKey {
            case profileID = "profile_id"
            case instanceID = "instance_id"
            case authorityEpoch = "authority_epoch"
            case capabilities
            case sessionCreate = "session_create"
        }

        /// The grant carries the process epoch; a profile authority keeps the epoch it booted with, so the
        /// two can differ on one instance. The described epoch is the one later replies are fenced on.
        func matches(_ endpoint: Endpoint) -> Bool {
            profileID.utf8.elementsEqual(endpoint.profileID.utf8) && instanceID == endpoint.instanceID
                && authorityEpoch > 0 && sessionCreate.sources.contains("gui")
                && Set(["durable-admission-v1", "event-replay-v1", "session-transcript-v1"])
                    .isSubset(of: Set(capabilities))
        }
    }

    enum Verdict: Equatable {
        case candidate
        case absent
        case starting
        case legacyEligible
        case indeterminate
    }

    static func advertisesStart(_ help: HermesLocalProcessOutput) -> Bool? {
        guard help.code == 0,
            let text = String(data: help.data, encoding: .utf8), text.hasPrefix("usage: hermes gateway attach ")
        else { return nil }
        let words = Set(text.split(whereSeparator: { $0.isWhitespace || "[],|".contains($0) }))
        return ["--start", "--json", "--timeout"].allSatisfy { words.contains($0) }
    }

    static func advertisesPreAttachGateway(code: Int32, help: Data) -> Bool {
        guard code == 0, let text = String(data: help, encoding: .utf8), text.hasPrefix("usage: hermes gateway "),
            text.contains("Manage the messaging gateway"), text.contains("positional arguments:")
        else { return false }
        // argparse repeats the full subcommand table, once in usage and again under positional arguments.
        let tables = text.split(separator: "{").dropFirst().compactMap { chunk -> [Substring]? in
            guard let end = chunk.firstIndex(of: "}") else { return nil }
            let commands = chunk[..<end].split(separator: ",", omittingEmptySubsequences: false)
            return commands.count > 1 ? commands : nil
        }
        guard tables.count == 2, tables[0] == tables[1] else { return false }
        let commands = Set(tables[0])
        return ["run", "start", "stop", "status"].allSatisfy { commands.contains($0) }
            && !commands.contains("attach")
    }

    /// Nil uses the active profile; an explicit "default" remains explicit.
    static func arguments(profile: String?) -> [String] {
        (profile.map { ["-p", $0] } ?? []) + ["gateway", "attach", "--json", "--timeout", "5"]
    }

    /// Consume a bounded pipe reply without exposing credentials or diagnostics.
    static func discover(executable: String, profile: String?, environment: [String: String]) async -> Verdict {
        do {
            let result = try await HermesLocalProcess.captureInMemory(
                executable, arguments: arguments(profile: profile), timeout: 6, environment: environment)
            return verdict(exitCode: result.code, output: result.data)
        } catch {
            return .indeterminate
        }
    }

    static func verdict(exitCode: Int32, output: Data) -> Verdict {
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: output) else {
            return .indeterminate
        }
        switch (exitCode, receipt.state, receipt.reasonCode, receipt.endpoint) {
        case (5, "absent", nil, nil):
            return .absent
        case (5, "starting", nil, nil), (5, "starting", "deadline", nil):
            return .starting
        case (3, "incompatible", "runtime_protocol", nil),
            (3, "incompatible", "session_authority_unavailable", nil):
            return .legacyEligible
        case (0, "ready", nil, .some(let endpoint)) where endpoint.isCoherent:
            return .candidate
        default:
            return .indeterminate
        }
    }

    private struct Receipt: Decodable {
        let state: String
        let reasonCode: String?
        let endpoint: Endpoint?

        enum CodingKeys: String, CodingKey {
            case state, endpoint
            case reasonCode = "reason_code"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            state = try values.decode(String.self, forKey: .state)
            // decode Optional explicitly: missing keys are not equivalent to JSON null.
            reasonCode = try values.decode(String?.self, forKey: .reasonCode)
            endpoint = try values.decode(Endpoint?.self, forKey: .endpoint)
        }
    }

    struct Endpoint: Decodable {
        let profileID: String
        let instanceID: String
        let authorityEpoch: Int
        let runtimeProtocol: Int
        let apiOrigin: String
        let supervisor: String
        let capabilities: [String]
        let codeSHA: String?
        let controlHome: String?

        enum CodingKeys: String, CodingKey {
            case profileID = "profile_id"
            case instanceID = "instance_id"
            case authorityEpoch = "authority_epoch"
            case runtimeProtocol = "runtime_protocol"
            case apiOrigin = "api_origin"
            case supervisor, capabilities
            case codeSHA = "code_sha"
            case controlHome = "control_home"
        }

        var isCoherent: Bool {
            guard !profileID.isEmpty, !instanceID.isEmpty, authorityEpoch > 0, runtimeProtocol == 1,
                capabilities.contains("session-authority-v1"),
                ["none", "systemd", "launchd", "windows", "external"].contains(supervisor),
                let url = URLComponents(string: apiOrigin),
                ["http", "https"].contains(url.scheme ?? ""),
                url.user == nil, url.password == nil, url.path.isEmpty,
                url.query == nil, url.fragment == nil,
                let port = url.port, (1...65535).contains(port),
                let host = url.host
            else { return false }
            return Self.isNumericLoopback(host)
        }

        private static func isNumericLoopback(_ host: String) -> Bool {
            let address = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            var ipv4 = in_addr()
            if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
                return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
            }
            var ipv6 = in6_addr()
            guard address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 else { return false }
            return withUnsafeBytes(of: ipv6) { bytes in
                bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
            }
        }
    }
}
