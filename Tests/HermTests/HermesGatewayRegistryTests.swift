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
