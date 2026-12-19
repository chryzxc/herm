import Foundation
import Testing

@testable import Herm

@MainActor
struct HermesGatewayRegistryTests {
    private var settings: GatewayConnectionSettings {
        var settings = GatewayConnectionSettings()
        settings.mode = .ssh
        settings.name = "Home Linux"
        settings.sshHost = "fixture@host.invalid:2222"
        return settings
    }

    @Test func registersInAgentRegistryWithoutActivatingTheSSHRelay() async throws {
        var actions: [String] = []
        let registry = HermesGatewayRegistry(
            control: { verb in
                actions.append(verb.rawValue)
                switch verb {
                case .status: return ["state": "serving", "url": "http://127.0.0.1:4183"]
                case .launch:
                    return ["url": "http://127.0.0.1:4183/webapp/launch#ticket=" + String(repeating: "a", count: 43)]
                }
            },
            request: { request in
                let path = try #require(request.url?.path)
                actions.append((request.httpMethod ?? "GET") + " " + path)
                if path == "/webapp/window-session" {
                    #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:4183")
                    #expect(request.httpBody == nil)
                    return (200, ["token": String(repeating: "b", count: 43)])
                }
                #expect(request.value(forHTTPHeaderField: "X-Hermes-Session-Token") != nil)
                if request.httpMethod == "GET" { return (200, ["connections": []]) }
                let body = try #require(request.httpBody)
                let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(payload["host"] as? String == "host.invalid")
                #expect(payload["port"] as? Int == 2222)
                #expect(payload["user"] as? String == "fixture")
                #expect(payload["token"] == nil)
                return (200, ["ok": true, "connection": payload])
            })
        try await registry.register(settings)
        #expect(
            actions == [
                "webapp-status", "webapp-launch", "POST /webapp/window-session", "GET /api/gateway-connections",
                "POST /api/gateway-connections",
            ])
    }

    @Test func unavailableWebappDoesNotLaunchOrWrite() async {
        let registry = HermesGatewayRegistry(
            control: { verb in
                #expect(verb == .status)
                return ["state": "off"]
            },
            request: { _ in
                Issue.record("An unavailable Webapp must not receive a request.")
                return (500, [:])
            })
        await #expect(throws: GatewayConnectionError.self) { try await registry.register(settings) }
    }

    @Test(arguments: [false, true])
    func registrationKeepsTheExistingAgentEntry(sameDestination: Bool) async throws {
        let credential = String(repeating: "a", count: 43)
        let registry = HermesGatewayRegistry(
            control: { verb in
                switch verb {
                case .status: ["state": "serving", "url": "http://127.0.0.1:4183"]
                case .launch: ["url": "http://127.0.0.1:4183/webapp/launch#ticket=" + credential]
                }
            },
            request: { request in
                switch (request.httpMethod, request.url?.path) {
                case ("POST", "/webapp/window-session"):
                    return (200, ["token": credential])
                case ("GET", "/api/gateway-connections"):
                    return (
                        200,
                        [
                            "connections": [
                                [
                                    "id": "agent-id", "kind": "ssh", "label": settings.name.lowercased(),
                                    "host": sameDestination ? "host.invalid" : "other.invalid", "user": "fixture",
                                    "port": 2222, "remoteHermesPath": "/opt/hermes/bin/hermes",
                                ]
                            ]
                        ]
                    )
                default:
                    Issue.record("Registration must preserve the existing Agent gateway.")
                    return (500, [:])
                }
            })
        if sameDestination {
            try await registry.register(settings)
        } else {
            do {
                try await registry.register(settings)
                Issue.record("Expected the SSH destination conflict.")
            } catch {
                #expect(error.localizedDescription.contains("different SSH destination in Hermes Agent"))
            }
            do {
                _ = try await registry.sshRelay(for: settings)
                Issue.record("Expected the same SSH destination conflict on reconnect.")
            } catch {
                #expect(error.localizedDescription.contains("different SSH destination in Hermes Agent"))
            }
        }
    }

    @Test(arguments: [false, true])
    func sshRelayUsesTheAgentsRegisteredTransport(registered: Bool) async throws {
        let origin = "http://127.0.0.1:4183"
        let credential = String(repeating: "a", count: 43)
        let ticket = String(repeating: "b", count: 43)
        var paths: [String] = []
        let registry = HermesGatewayRegistry(
            control: { verb in
                switch verb {
                case .status: ["state": "serving", "url": origin]
                case .launch: ["url": origin + "/webapp/launch#ticket=" + ticket]
                }
            },
            request: { request in
                let url = try #require(request.url)
                #expect(url.host == "127.0.0.1")
                #expect(url.port == 4183)
                paths.append(url.path)
                switch url.path {
                case "/webapp/window-session":
                    return (200, ["token": credential])
                case "/api/gateway-connections":
                    let rows: [[String: Any]] =
                        registered
                        ? [
                            [
                                "id": "agent-id", "kind": "ssh", "label": "Renamed", "host": "host.invalid",
                                "port": 2222, "user": "fixture",
                            ]
                        ] : []
                    return (200, ["connections": rows])
                case "/api/gateway-connections/agent-id/ssh", "/api/webapp/socket-ticket":
                    #expect(request.httpMethod == "POST")
                    #expect(request.value(forHTTPHeaderField: "Origin") == origin)
                    #expect(request.value(forHTTPHeaderField: "X-Hermes-Session-Token") == credential)
                    if url.path.hasSuffix("/ssh") {
                        return (200, ["ok": true, "connected": true, "baseUrl": "http://127.0.0.1:12345"])
                    }
                    #expect(url.query == "socket=relay")
                    return (200, ["ticket": ticket])
                default:
                    Issue.record("Unexpected Agent request.")
                    return (500, [:])
                }
            })
        if !registered {
            await #expect(throws: GatewayConnectionError.self) { try await registry.sshRelay(for: settings) }
            #expect(paths == ["/webapp/window-session", "/api/gateway-connections"])
            return
        }
        let relay = try await registry.sshRelay(for: settings)
        #expect(relay.base.absoluteString == origin + "/api/relay/agent-id")
        let socket = try await relay.socketRequest()
        #expect(socket.url?.scheme == "ws")
        #expect(socket.url?.port == 4183)
        #expect(socket.url?.path == "/api/relay/agent-id/api/ws")
        #expect(socket.url?.query == "relay_ticket=" + ticket)
        #expect(socket.value(forHTTPHeaderField: "Origin") == origin)
        #expect(socket.value(forHTTPHeaderField: "Authorization") == nil)
        let display = try await relay.displayURL(ticket: "screen&test")
        #expect(display.path == "/api/relay/agent-id/api/display/ws")
        #expect(display.query == "display_ticket=screen%26test&relay_ticket=" + ticket)
        #expect(
            paths == [
                "/webapp/window-session", "/api/gateway-connections", "/api/gateway-connections/agent-id/ssh",
                "/api/webapp/socket-ticket", "/api/webapp/socket-ticket",
            ])
    }

    @Test func rejectsLaunchCredentialForDifferentOrigin() async {
        let registry = HermesGatewayRegistry(
            control: { verb in
                if verb == .status { return ["state": "serving", "url": "http://127.0.0.1:4183"] }
                return ["url": "http://127.0.0.1:4184/webapp/launch#ticket=" + String(repeating: "a", count: 43)]
            },
            request: { _ in
                Issue.record("A launch credential must not leave the confirmed listener origin.")
                return (500, [:])
            })
        await #expect(throws: GatewayConnectionError.self) { try await registry.register(settings) }
    }

    @Test func addingGatewayDoesNotPublishOrPersistUntilAgentConfirms() async throws {
        let suite = "herm-registry-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var agentAvailable = false
        var attempts = 0
        let store = GatewayConnectionStore(
            defaults: defaults, environment: [:],
            registerNewGateway: { gateway, token in
                attempts += 1
                #expect(gateway.name == "Home Linux")
                #expect(token == nil)
                #expect(defaults.data(forKey: "gateway.savedConnections") == nil)
                if !agentAvailable { throw GatewayConnectionError.unavailable("Registry unavailable") }
            })

        await #expect(throws: GatewayConnectionError.self) { try await store.saveAlongside(settings, token: "") }
        #expect(store.connections.isEmpty)
        #expect(defaults.data(forKey: "gateway.savedConnections") == nil)

        agentAvailable = true
        let saved = try await store.saveAlongside(settings, token: "")
        #expect(store.connections == [saved])
        #expect(saved.connectsAlongside == true)
        #expect(attempts == 2)
    }

    @Test func newRemoteURLRegistersBeforeSavingItsLocalCredential() async throws {
        let suite = "herm-registry-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var steps: [String] = []
        let credential = UUID().uuidString
        let store = GatewayConnectionStore(
            defaults: defaults, environment: [:],
            writeToken: { _, value in
                #expect(value == credential)
                steps.append("local credential")
            },
            registerNewGateway: { _, value in
                #expect(value == credential)
                #expect(defaults.data(forKey: "gateway.savedConnections") == nil)
                steps.append("agent registry")
            })
        var gateway = GatewayConnectionSettings()
        gateway.mode = .remote
        gateway.name = "Remote fixture"
        gateway.remoteURL = "https://host.invalid"
        _ = try await store.saveAlongside(gateway, token: credential)
        #expect(steps == ["agent registry", "local credential"])
    }
}
