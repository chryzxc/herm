import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct GatewayConnectionTests {
    private enum LegacyLaunchIntercepted: Error { case attempted }

    @Test(arguments: ["help", "discovery", "silent-discovery", "legacy-startup"])
    func localConnectionPublishesRedactedCommandFailure(stage: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("hermes")
        let script = """
            #!/bin/sh
            diagnostic() {
                printf '%s\n' 'A previous update did not restart running gateways.' 'token=fixture' >&2
            }
            case "$*" in
                'gateway --help')
                    [ "$FAIL_STAGE" = discovery ] || diagnostic
                    [ "$FAIL_STAGE" = help ] && exit 3
                    exit 0 ;;
                'config path') printf '%s\n' /scratch/profile/config.yaml; exit 0 ;;
                'gateway attach --help')
                    echo 'usage: hermes gateway attach [-h] [--json] [--timeout TIMEOUT]'
                    exit 0 ;;
                'gateway attach --json --timeout 5')
                    if [ "$FAIL_STAGE" = legacy-startup ]; then
                        printf '%s\n' '{"state":"absent","reason_code":null,"endpoint":null}'
                        exit 5
                    fi
                    printf '%s\n' '{"state":"inaccessible","reason_code":"fixture","endpoint":null}'
                    [ "$FAIL_STAGE" = discovery ] && diagnostic ;;
            esac
            exit 3
            """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cli = HermesLocalGatewayAttach.CLI(
            executable: executable.path, environment: ["FAIL_STAGE": stage], profile: nil)
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(), localCLI: cli,
            legacyLaunchInterceptor: { throw HermesGateway.GatewayError.backendUnavailable })
        defer { gateway.close() }
        var publishedIssue: String?
        gateway.onConnectionChange = { [weak gateway] connected in
            if !connected { publishedIssue = gateway?.lastFailure }
        }
        for _ in 0..<2 {
            publishedIssue = nil
            await #expect(throws: GatewayConnectionError.self) { try await gateway.connect() }
            #expect(publishedIssue == "A previous update did not restart running gateways.  ·  token: ••••")
        }
    }

    @Test func localLegacyLaunchInterceptorWiring() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        var launches = 0
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "default", expectedProfileAuthority: authority,
                discover: { (5, Data(#"{"state":"absent","reason_code":null,"endpoint":null}"#.utf8)) },
                onLegacyStart: {}),
            legacyLaunchInterceptor: {
                launches += 1
                throw LegacyLaunchIntercepted.attempted
            })
        defer { gateway.close() }
        do {
            try await gateway.connect()
            Issue.record("Expected the Local legacy launch to be intercepted")
        } catch LegacyLaunchIntercepted.attempted {
            #expect(launches == 1)
        }
    }

    @Test(arguments: ["absent", "starting", "start-failed", "help-failed", "unsupported"])
    func localNativeGatewayStartsThroughTheProfileCLI(scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profileHome = try HermesLocalGatewayAttach.ExpectedProfileAuthority.configDirectory(
            directory.appendingPathComponent("config.yaml").path
        ).value
        let (peer, _, port) = try LocalGatewayOwnerFixture.startPeer("hold", profile: profileHome)
        defer { if peer.isRunning { peer.terminate() } }
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port, profile: profileHome)
        try receipt.write(to: directory.appendingPathComponent("receipt"))
        let executable = directory.appendingPathComponent("hermes")
        let script = #"""
            #!/bin/sh
            [ "$1" = -p ] && [ "$2" = fixture ] || exit 2
            shift 2
            case "$*" in
                'gateway --help') exit 0 ;;
                'config path') echo "$FIXTURE/config.yaml" ;;
                'gateway attach --json --timeout 5')
                    if [ "$SCENARIO" = starting ]; then
                        if [ -f "$FIXTURE/discovered" ]; then
                            cat "$FIXTURE/receipt"
                            exit 0
                        fi
                        touch "$FIXTURE/discovered"
                        echo '{"state":"starting","reason_code":"deadline","endpoint":null}'
                    else
                        echo '{"state":"absent","reason_code":null,"endpoint":null}'
                    fi
                    exit 5 ;;
                'gateway attach --help')
                    [ "$SCENARIO" != help-failed ] || exit 1
                    if [ "$SCENARIO" = unsupported ]; then
                        echo 'usage: hermes gateway attach [-h] [--json] [--timeout TIMEOUT]'
                        exit 0
                    fi
                    echo 'usage: hermes gateway attach [-h] [--json] [--start | --recover] [--timeout TIMEOUT]' ;;
                'gateway attach --json --start --timeout 25')
                    echo start >> "$FIXTURE/starts"
                    if [ "$SCENARIO" = start-failed ]; then
                        echo '{"state":"absent","reason_code":null,"endpoint":null}'
                        exit 5
                    fi
                    cat "$FIXTURE/receipt" ;;
                'gateway tickets --serve --json')
                    exec /usr/bin/python3 -u - 3<&0 <<'PYTHON'
            import json, os
            with open(os.environ['FIXTURE'] + '/receipt') as receipt:
                endpoint = json.load(receipt)['endpoint']
            print(json.dumps(dict(type='hello', protocol=1, endpoint=endpoint)))
            for line in os.fdopen(3):
                request = json.loads(line)
                print(json.dumps(dict(id=request['id'], ok=True, ticket='synthetic')))
            PYTHON
                    ;;
                *) exit 2 ;;
            esac
            """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cli = HermesLocalGatewayAttach.CLI(
            executable: executable.path,
            environment: ["FIXTURE": profileHome, "SCENARIO": scenario, "PATH": "/usr/bin:/bin"],
            profile: "fixture")
        var legacyLaunches = 0
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(), localCLI: cli,
            legacyLaunchInterceptor: {
                legacyLaunches += 1
                throw LegacyLaunchIntercepted.attempted
            })
        defer { gateway.close() }
        if scenario == "absent" {
            async let first: Void = gateway.connect()
            async let second: Void = gateway.connect()
            _ = try await (first, second)
        } else if scenario == "starting" {
            await #expect(throws: GatewayConnectionError.starting) { try await gateway.connect() }
            #expect(gateway.isStartingLocalGateway)
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            while gateway.nativeIdentity == nil && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
        } else if scenario == "unsupported" {
            await #expect(throws: LegacyLaunchIntercepted.self) { try await gateway.connect() }
        } else {
            await #expect(throws: HermesGateway.GatewayError.self) { try await gateway.connect() }
        }
        #expect(!gateway.isStartingLocalGateway)
        #expect((gateway.nativeIdentity != nil) == (scenario == "absent" || scenario == "starting"))
        let starts = directory.appendingPathComponent("starts")
        if scenario == "absent" || scenario == "start-failed" {
            #expect(try String(contentsOf: starts, encoding: .utf8) == "start\n")
        } else {
            #expect(!FileManager.default.fileExists(atPath: starts.path))
        }
        #expect(legacyLaunches == (scenario == "unsupported" ? 1 : 0))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_TEST_OWNER_ISOLATED"] == "yes"))
    func localNativeOwnerAvoidsLegacyLaunch() async throws {
        let owner = try LocalGatewayOwnerFixture.IsolatedOwner.configured(ProcessInfo.processInfo.environment)
        let before = try await owner.grant()
        let first = try #require(
            HermesLocalGatewayAttach.grant(
                exitCode: before.code, output: before.data, expectedProfileAuthority: owner.expectedProfileAuthority))
        var launches = 0
        for httpFirst in [false, true] {
            let gateway = HermesGateway(
                connectionSettings: GatewayConnectionSettings(), localCLI: owner.cli,
                legacyLaunchInterceptor: {
                    launches += 1
                    throw LegacyLaunchIntercepted.attempted
                })
            defer { gateway.close() }
            if !httpFirst {
                _ = try await gateway.request("runtime.describe", params: ["profile": owner.profile])
            }
            for profile in [owner.profile, "second", owner.profile] {
                let rows = try await gateway.fetchHTTP("/api/profiles/sessions?profile=\(profile)&limit=20")
                let sessions = try #require(rows["sessions"] as? [[String: Any]])
                #expect(sessions.contains { $0["id"] as? String == "seed-\(profile)" })
                let scoped = try await gateway.request(
                    "session.list", params: ["profile": profile, "scope": "stored", "limit": 20])
                let stored = try #require(scoped["sessions"] as? [[String: Any]])
                #expect(stored.contains { ($0["id"] as? String ?? $0["session_id"] as? String) == "seed-\(profile)" })
            }
            try await gateway.connect()
            let identity = try #require(gateway.nativeIdentity)
            #expect(identity.instanceID == first.endpoint.instanceID)
            #expect(owner.expectedProfileAuthority.matches(identity.profileID))
        }
        let after = try await owner.grant()
        let second = try #require(
            HermesLocalGatewayAttach.grant(
                exitCode: after.code, output: after.data, expectedProfileAuthority: owner.expectedProfileAuthority))
        #expect(first.endpoint.instanceID == second.endpoint.instanceID)
        #expect(first.endpoint.authorityEpoch == second.endpoint.authorityEpoch)
        #expect(launches == 0, "Normal Local connection attempted a legacy launch despite an eligible owner")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_TEST_OWNER_ISOLATED"] == "yes"))
    func ordinaryLocalMultiProfileWorkflow() async throws {
        let owner = try LocalGatewayOwnerFixture.IsolatedOwner.configured(ProcessInfo.processInfo.environment)
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(), localCLI: owner.cli,
            legacyLaunchInterceptor: { throw LegacyLaunchIntercepted.attempted })
        defer { gateway.close() }
        let created = try await gateway.request("session.create", params: ["profile": "second"])
        let session = try #require(created["session_id"] as? String)
        let scope = ["profile": "second", "session_id": session]
        var rename = scope
        rename["title"] = "fixture rename"
        _ = try await gateway.request("session.title", params: rename)
        try await LocalGatewayOwnerConversation.exercise(gateway, session: session, selectedProfile: owner.profile)
        let rows = try await gateway.fetchHTTP("/api/profiles/sessions?profile=second&limit=100")
        let sessions = try #require(rows["sessions"] as? [[String: Any]])
        #expect(sessions.contains { $0["id"] as? String == session && $0["title"] as? String == "fixture rename" })
    }

    @Test func nativeOwnerIsolationRequired() throws {
        #expect(throws: LocalGatewayOwnerFixture.IsolationError.self) {
            try LocalGatewayOwnerFixture.IsolatedOwner.configured([:])
        }
        #expect(throws: LocalGatewayOwnerFixture.IsolationError.self) {
            try LocalGatewayOwnerFixture.IsolatedOwner.configured([
                "HERM_TEST_OWNER_ISOLATED": "yes", "HERM_TEST_OWNER_ROOT": NSHomeDirectory(),
                "HERM_TEST_OWNER_HOME": NSHomeDirectory(), "HERM_TEST_OWNER_HERMES_HOME": NSHomeDirectory(),
                "HERM_TEST_OWNER_BIN": "/usr/bin", "HERM_TEST_OWNER_PROFILE": "default",
            ])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_TEST_OWNER_ISOLATED"] == "yes"))
    func nativeRealOwnerHandshake() async throws {
        let owner = try LocalGatewayOwnerFixture.IsolatedOwner.configured(ProcessInfo.processInfo.environment)
        var launches = 0
        var firstIdentity: HermesLocalGatewayAttach.Endpoint?
        func connectOwner(recordIdentity: Bool) async throws {
            let gateway = HermesGateway(
                connectionSettings: GatewayConnectionSettings(),
                nativeStaging: .init(
                    profile: owner.profile,
                    expectedProfileAuthority: owner.expectedProfileAuthority,
                    discover: {
                        let result = try await owner.grant()
                        guard
                            let grant = HermesLocalGatewayAttach.grant(
                                exitCode: result.code, output: result.data,
                                expectedProfileAuthority: owner.expectedProfileAuthority)
                        else {
                            throw LocalGatewayOwnerFixture.IsolationError.unavailable
                        }
                        if recordIdentity {
                            firstIdentity = grant.endpoint
                        } else {
                            guard
                                let firstIdentity,
                                grant.endpoint.profileID.utf8.elementsEqual(firstIdentity.profileID.utf8),
                                grant.endpoint.instanceID == firstIdentity.instanceID,
                                grant.endpoint.authorityEpoch == firstIdentity.authorityEpoch
                            else { throw LocalGatewayOwnerFixture.IsolationError.unavailable }
                        }
                        return (result.code, result.data)
                    },
                    onLegacyStart: { launches += 1 }))
            defer { gateway.close() }
            try await gateway.connect()
            #expect(gateway.nativeVerified)
        }
        try await connectOwner(recordIdentity: true)
        try await connectOwner(recordIdentity: false)
        #expect(launches == 0)
    }

    @Test func nativeChatRequestsUseVerifiedOwner() async throws {
        let (peer, output, port) = try LocalGatewayOwnerFixture.startPeer("chat")
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port)
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "default", expectedProfileAuthority: authority, discover: { (0, receipt) }, onLegacyStart: {}))
        let created = try await gateway.request(
            "session.create",
            params: [
                "cwd": "/work", "idempotency_key": "draft-1", "profile": "default",
            ], sharedBrowserTabs: [])
        #expect(created["session_id"] as? String == "fixture-session")
        let admitted = try await gateway.request(
            "prompt.submit",
            params: [
                "session_id": "fixture-session", "text": "hello", "profile": "default",
            ], sharedBrowserTabs: [])
        #expect(admitted["status"] as? String == "streaming")
        #expect(admitted["admission_id"] as? String == "admission-1")
        gateway.close()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        peer.waitUntilExit()
        #expect(peer.terminationStatus == 0)
        #expect(result.contains("chat=2"))
    }

    @Test func nativeLocalHandshake() async throws {
        let cases: [(String, String, String, String)] = [
            ("canonical", "default", "/scratch/default", "/scratch/default"),
            ("canonical", "named", "/scratch/target", "/scratch/target"),
            ("predial", "named", "/scratch/target", "/scratch/sibling"),
            ("predial", "named", "/scratch/target", "/scratch/alias"),
            ("predial", "named", "/scratch/target", "/scratch/Target"),
            ("wrong", "default", "/scratch/default", "/scratch/default"),
            ("missing", "default", "/scratch/default", "/scratch/default"),
            ("mismatch", "default", "/scratch/default", "/scratch/default"),
            ("epoch-mismatch", "default", "/scratch/default", "/scratch/default"),
            ("no-gui", "default", "/scratch/default", "/scratch/default"),
            ("no-authority", "default", "/scratch/default", "/scratch/default"),
            ("missing-cap-durable-admission-v1", "default", "/scratch/default", "/scratch/default"),
            ("missing-cap-event-replay-v1", "default", "/scratch/default", "/scratch/default"),
            ("missing-cap-session-transcript-v1", "default", "/scratch/default", "/scratch/default"),
        ]
        for (mode, selector, expected, advertised) in cases {
            let (peer, output, port) = try LocalGatewayOwnerFixture.startPeer(mode, profile: advertised)
            let receipt = try LocalGatewayOwnerFixture.receipt(port: port, profile: advertised)
            let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority(expected))
            var launches = 0
            let settings = GatewayConnectionSettings()
            let gateway = HermesGateway(
                connectionSettings: settings,
                nativeStaging: .init(
                    profile: selector, expectedProfileAuthority: authority,
                    discover: { (0, receipt) }, onLegacyStart: { launches += 1 }))
            // A profile authority may keep an older epoch than the grant's process epoch; the described one wins.
            if mode == "canonical" || mode == "epoch-mismatch" {
                try await gateway.connect()
                #expect(gateway.nativeVerified)
                let identity = try #require(gateway.nativeIdentity)
                #expect(identity.profileID.utf8.elementsEqual(advertised.utf8))
                #expect(identity.instanceID == "fixture-owner")
                #expect(identity.authorityEpoch == (mode == "canonical" ? 1 : 2))
            } else {
                await #expect(throws: (any Error).self) { try await gateway.connect() }
                #expect(!gateway.nativeVerified)
            }
            gateway.close()
            let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            peer.waitUntilExit()
            #expect(peer.terminationStatus == 0)
            let noRPC = ["wrong", "missing", "no-authority"].contains(mode)
            let marker = mode == "predial" ? "socket=0" : (noRPC ? "rpc=0" : "rpc=1")
            #expect(result.contains(marker))
            #expect(launches == 0)
        }
        for invalid in ["", "/", "relative", "/a//b", "/a/./b", "/a/../b", "/a/", "/a/\n"] {
            #expect(HermesLocalGatewayAttach.ExpectedProfileAuthority(invalid)?.value == nil)
        }
        let unicode = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/é"))
        #expect(!unicode.matches("/scratch/e\u{301}"))
    }

    @Test func nativeGenerationFencesStaleEvent() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        let (first, firstOutput, firstPort) = try LocalGatewayOwnerFixture.startPeer("canonical")
        let (second, secondOutput, secondPort) = try LocalGatewayOwnerFixture.startPeer("canonical")
        let receipts = try [firstPort, secondPort].map { try LocalGatewayOwnerFixture.receipt(port: $0) }
        var discoveries = 0
        var events: [String] = []
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "default", expectedProfileAuthority: authority,
                discover: {
                    defer { discoveries += 1 }
                    return (0, receipts[discoveries])
                }, onLegacyStart: { Issue.record("unexpected fallback") }))
        gateway.onEvent = { type, _ in events.append(type) }
        try await gateway.connect()
        let old = try #require(gateway.nativeIdentity)
        gateway.close()
        #expect(gateway.nativeIdentity == nil)
        try await gateway.connect()
        let current = try #require(gateway.nativeIdentity)
        #expect(current.generation > old.generation)
        let event = URLSessionWebSocketTask.Message.string(#"{"method":"event","params":{"type":"fixture"}}"#)
        await gateway.receive(event, nativeGeneration: old.generation)
        #expect(events == ["gateway.ready", "gateway.ready"])
        await gateway.receive(event, nativeGeneration: current.generation)
        #expect(events == ["gateway.ready", "gateway.ready", "fixture"])
        #expect(gateway.nativeIdentity?.generation == current.generation)

        // Reuse an ID deliberately: a delayed frame from the old socket must
        // not resolve a waiter belonging to the newly verified owner.
        let response = Task { @MainActor in
            try await gateway.waitForResponse(id: 9001, timeout: 15, nativeGeneration: current.generation) {}
        }
        while gateway.pending[9001] == nil { await Task.yield() }
        let stale = URLSessionWebSocketTask.Message.string(#"{"id":9001,"result":{"value":"old"}}"#)
        await gateway.receive(stale, nativeGeneration: old.generation)
        #expect(gateway.pending[9001] != nil)
        let fresh = URLSessionWebSocketTask.Message.string(#"{"id":9001,"result":{"value":"new"}}"#)
        await gateway.receive(fresh, nativeGeneration: current.generation)
        let resolved = try await response.value
        #expect(resolved.object["value"] as? String == "new")
        gateway.close()
        for (peer, output) in [(first, firstOutput), (second, secondOutput)] {
            _ = output.fileHandleForReading.readDataToEndOfFile()
            peer.waitUntilExit()
            #expect(peer.terminationStatus == 0)
        }
        #expect(discoveries == 2)
    }

    @Test(arguments: ["drop", "stall", "foreground-failure"])
    func verifiedNativeDropReconnectsWithoutLaunchingLegacy(scenario: String) async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        let (first, _, firstPort) = try LocalGatewayOwnerFixture.startPeer(scenario == "stall" ? "stall" : "canonical")
        defer { if first.isRunning { first.terminate() } }
        let (second, _, secondPort) = try LocalGatewayOwnerFixture.startPeer("canonical")
        defer { if second.isRunning { second.terminate() } }
        let rejected = scenario == "foreground-failure" ? try LocalGatewayOwnerFixture.startPeer("slow-mismatch") : nil
        defer { if let process = rejected?.0, process.isRunning { process.terminate() } }
        let firstReceipt = try LocalGatewayOwnerFixture.receipt(port: firstPort)
        let secondReceipt = try LocalGatewayOwnerFixture.receipt(port: secondPort)
        let rejectedReceipt = try rejected.map { try LocalGatewayOwnerFixture.receipt(port: $0.2) }
        let absent = Data(#"{"state":"absent","reason_code":null,"endpoint":null}"#.utf8)
        var discoveries = 0
        var launches = 0
        var states: [Bool] = []
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "default", expectedProfileAuthority: authority,
                discover: {
                    discoveries += 1
                    switch discoveries {
                    case 1: return (0, firstReceipt)
                    case 2: return rejectedReceipt.map { (0, $0) } ?? (5, absent)
                    default: return (0, secondReceipt)
                    }
                }, onLegacyStart: {}),
            legacyLaunchInterceptor: {
                launches += 1
                throw LegacyLaunchIntercepted.attempted
            })
        defer { gateway.close() }
        gateway.onConnectionChange = { states.append($0) }
        try await gateway.connect()
        let old = try #require(gateway.nativeIdentity)
        let clock = ContinuousClock()
        if scenario != "stall" { first.terminate() }
        if rejectedReceipt != nil {
            let offlineDeadline = clock.now + .seconds(3)
            while !states.contains(false) && clock.now < offlineDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(states.contains(false))
            do {
                try await gateway.connect()
                Issue.record("The mismatched native owner should not pass verification")
            } catch HermesGateway.GatewayError.disconnected {
                // Automatic reconnect must outlive this foreground attempt.
            }
        }
        let deadline = clock.now + .seconds(scenario == "stall" ? 17 : 6)
        while (gateway.nativeIdentity?.generation ?? 0) <= old.generation && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(states.first == true)
        #expect(states.dropFirst().contains(false))
        #expect(states.last == true)
        #expect((gateway.nativeIdentity?.generation ?? 0) > old.generation)
        #expect(discoveries == 3)
        #expect(launches == 0)
    }

    @Test func nativeWriteTicketMatchesRouteAndAllSelectors() throws {
        let base = try #require(URL(string: "http://127.0.0.1:12345"))
        func scope(_ method: String, _ path: String, _ body: [String: Any] = [:]) throws -> (String, String?) {
            try HermesNativeHTTPRead.scope(method, url: GatewayConnectionSettings.endpoint(base, path), body: body)
        }
        #expect(try scope("POST", "/api/profiles").0 == "native-profile-create")
        let registry = try scope("PATCH", "/api/profiles/second", ["profile": "second"])
        #expect(registry.0 == "native-profile-registry" && registry.1 == "second")
        #expect(throws: HermesLocalProcessError.self) {
            try scope("DELETE", "/api/profiles/second?profile=default")
        }
        #expect(throws: HermesLocalProcessError.self) {
            try scope("PUT", "/api/config?profile=all", ["profile": "second"])
        }
    }

    @Test(arguments: [true, false])
    func nativeTicketBrokerReusesOneProcessAndVerifiesItsOwner(matchingOwner: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("hermes")
        let endpointJSON = """
            {"profile_id":"/fixture","instance_id":"owner","authority_epoch":3,"runtime_protocol":1,
             "api_origin":"http://127.0.0.1:12345","supervisor":"none","capabilities":["session-authority-v1"]}
            """
        let endpoint = try JSONDecoder().decode(HermesLocalGatewayAttach.Endpoint.self, from: Data(endpointJSON.utf8))
        let peer = matchingOwner ? endpointJSON : endpointJSON.replacingOccurrences(of: "\"owner\"", with: "\"other\"")
        let script = """
            #!/bin/sh
            [ "$*" = "gateway tickets --serve --json" ] || exit 1
            exec /usr/bin/python3 -u - 3<&0 <<'PYTHON'
            import json, os
            endpoint = json.loads('''\(peer)''')
            print(json.dumps(dict(type='hello', protocol=1, endpoint=endpoint)))
            for line in os.fdopen(3):
                request = json.loads(line)
                profile = request.get('profile', 'launch')
                reply = dict(id=request['id'], ok=profile != 'denied')
                if reply['ok']:
                    reply['ticket'] = f"{os.getpid()}:{request['purpose']}:{profile}:{request['id']}"
                print(json.dumps(reply))
            PYTHON
            """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let cli = HermesLocalGatewayAttach.CLI(executable: executable.path, environment: [:], profile: nil)
        let broker = HermesNativeHTTPRead.TicketBroker(cli: cli, endpoint: endpoint)
        defer { broker.close() }
        if !matchingOwner {
            await #expect(throws: HermesLocalProcessError.self) { try await broker.ticket() }
            return
        }
        async let interactive = broker.ticket(purpose: "interactive")
        async let http = broker.ticket(routeProfile: "second")
        let first = try await interactive.split(separator: ":")
        let second = try await http.split(separator: ":")
        await #expect(throws: HermesLocalProcessError.self) { try await broker.ticket(routeProfile: "denied") }
        let third = try await broker.ticket(routeProfile: "second").split(separator: ":")
        #expect(first.count == 4 && second.count == 4 && third.count == 4)
        #expect(first.dropFirst().prefix(2) == ["interactive", "launch"])
        #expect(second.dropFirst().prefix(2) == ["native-http", "second"])
        #expect(second.dropFirst().prefix(2) == third.dropFirst().prefix(2))
        #expect(Set([first.first, second.first, third.first]).count == 1)
        #expect(Set([first.last, second.last, third.last]).count == 3)
    }

    @Test func nativeHistoryReadsUseFreshOwnerGrantsAndDoNotFallbackOnDenial() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        let (peer, _, port) = try LocalGatewayOwnerFixture.startPeer("http-reads")
        defer { if peer.isRunning { peer.terminate() } }
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port)
        var mints = 0
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "default", expectedProfileAuthority: authority, discover: { (0, receipt) }, onLegacyStart: {},
                httpTicket: { launchProfile, endpoint, routeProfile in
                    #expect(launchProfile == "default" && endpoint.profileID == "/scratch/default")
                    let expected: [String?] = ["second", nil, "second", "parked"]
                    #expect(mints < expected.count && routeProfile == expected[mints])
                    mints += 1
                    return "fixture-read-\(mints)"
                }),
            legacyLaunchInterceptor: { throw LegacyLaunchIntercepted.attempted })
        defer { gateway.close() }
        let rpc = HermesControlRPC(client: gateway)
        let archive = try await rpc.archivedSidebarSessions(scope: .profile("second"))
        #expect(archive.sessions.first?.id == "stored" && !archive.isIncomplete)
        let sidebar = try await rpc.allProfileSidebarSessions(limit: 20)
        let recent = try #require(sidebar["recents"] as? [String: Any])
        #expect((recent["sessions"] as? [[String: Any]])?.count == 1)
        #expect((sidebar["errors"] as? [[String: String]])?.first?["profile"] == "parked")
        #expect(mints == 4)
    }

    @Test func nativeOwnerAbsentAllowsLegacyEntryFromHTTPAndRPC() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        let cases: [(Int32, String)] = [
            (5, #"{"state":"absent","reason_code":null,"endpoint":null}"#),
            (3, #"{"state":"incompatible","reason_code":"runtime_protocol","endpoint":null}"#),
            (3, #"{"state":"incompatible","reason_code":"session_authority_unavailable","endpoint":null}"#),
        ]
        for (code, json) in cases {
            let receipt = Data(json.utf8)
            var legacySelections = 0
            var launches = 0
            let gateway = HermesGateway(
                connectionSettings: GatewayConnectionSettings(),
                nativeStaging: .init(
                    profile: "default", expectedProfileAuthority: authority,
                    discover: { (code, receipt) }, onLegacyStart: { legacySelections += 1 }),
                legacyLaunchInterceptor: {
                    launches += 1
                    throw LegacyLaunchIntercepted.attempted
                })
            await #expect(throws: LegacyLaunchIntercepted.attempted) {
                _ = try await gateway.fetchHTTP("/api/status")
            }
            await #expect(throws: LegacyLaunchIntercepted.attempted) {
                _ = try await gateway.request("ping", params: [:])
            }
            #expect(legacySelections == 2)
            #expect(launches == 2)
            gateway.close()
        }
    }

    @Test func nativeRefusalDoesNotFallback() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        for reason in ["authorization", "profile_mismatch"] {
            let receipt = Data(#"{"state":"inaccessible","reason_code":"\#(reason)","endpoint":null}"#.utf8)
            var launches = 0
            let gateway = HermesGateway(
                connectionSettings: GatewayConnectionSettings(),
                nativeStaging: .init(
                    profile: "default", expectedProfileAuthority: authority,
                    discover: { (4, receipt) }, onLegacyStart: { launches += 1 }))
            await #expect(throws: (any Error).self) { try await gateway.connect() }
            #expect(gateway.nativeIdentity == nil)
            #expect(launches == 0)
            gateway.close()
        }
    }

    @Test func olderGatewayFallbackRequiresTwoMatchingCommandTablesWithoutAttach() {
        func help(_ usage: String, _ positional: String) -> Data {
            Data(
                "usage: hermes gateway {\(usage)}\nManage the messaging gateway\npositional arguments:\n{\(positional)}"
                    .utf8)
        }
        let old = "run,start,stop,restart,status,install"
        let current = old + ",attach,tickets"
        let updatedOld = old + ",list"
        #expect(HermesLocalGatewayAttach.advertisesPreAttachGateway(code: 0, help: help(old, old)))
        #expect(HermesLocalGatewayAttach.advertisesPreAttachGateway(code: 0, help: help(updatedOld, updatedOld)))
        #expect(!HermesLocalGatewayAttach.advertisesPreAttachGateway(code: 0, help: help(current, current)))
        #expect(!HermesLocalGatewayAttach.advertisesPreAttachGateway(code: 0, help: help(old, current)))
        #expect(!HermesLocalGatewayAttach.advertisesPreAttachGateway(code: 1, help: help(old, old)))
    }

    @Test func localNativeDiscoveryArgumentsAndPipe() async throws {
        let suffix = ["gateway", "attach", "--json", "--timeout", "5"]
        #expect(HermesLocalGatewayAttach.arguments(profile: nil) == suffix)
        #expect(HermesLocalGatewayAttach.arguments(profile: "default") == ["-p", "default"] + suffix)
        #expect(HermesLocalGatewayAttach.arguments(profile: "named profile") == ["-p", "named profile"] + suffix)
        #expect(try await LocalGatewayOwnerFixture.exercisePipe())
        let json = #"{"state":"absent","reason_code":null,"endpoint":null}"#
        let result = try await HermesLocalProcess.captureInMemory(
            "/usr/bin/printf", arguments: ["%s", json], timeout: 2, environment: [:])
        #expect(result.code == 0)
        #expect(result.data == Data(json.utf8))
        #expect(HermesLocalGatewayAttach.verdict(exitCode: 5, output: result.data) == .absent)
        await #expect(throws: HermesLocalProcessError.self) {
            try await HermesLocalProcess.captureInMemory(
                "/usr/bin/printf", arguments: ["%s", json], timeout: 2, environment: [:], maxOutputBytes: 4)
        }
        await #expect(throws: HermesLocalProcessError.self) {
            try await HermesLocalProcess.captureInMemory(
                "/bin/sleep", arguments: ["2"], timeout: 0.05, environment: [:])
        }
    }

    @Test func localNativeConfigPathResolvesTheAuthorityDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = root.appendingPathComponent("owner")
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: false)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: owner)
        let configured = try HermesLocalGatewayAttach.ExpectedProfileAuthority.configDirectory(
            alias.appendingPathComponent("config.yaml").path)
        let expected = try HermesLocalGatewayAttach.ExpectedProfileAuthority.configDirectory(
            owner.appendingPathComponent("config.yaml").path)
        #expect(configured.matches(expected.value))
        #expect(!expected.matches(alias.path))
    }

    @Test func localNativeAttachVerdict() {
        let endpoint =
            #"{"profile_id":"profile","instance_id":"instance","authority_epoch":1,"#
            + #""runtime_protocol":1,"api_origin":"http://127.0.0.1:1234","supervisor":"none","#
            + #""capabilities":["session-authority-v1"]}"#
        func verdict(_ exitCode: Int32, _ json: String) -> HermesLocalGatewayAttach.Verdict {
            HermesLocalGatewayAttach.verdict(exitCode: exitCode, output: Data(json.utf8))
        }
        func receipt(_ state: String, _ reason: String, _ endpoint: String = "null") -> String {
            #"{"state":"\#(state)","reason_code":\#(reason),"endpoint":\#(endpoint)}"#
        }

        #expect(verdict(5, receipt("absent", "null")) == .absent)
        #expect(verdict(5, receipt("starting", "null")) == .starting)
        #expect(verdict(5, receipt("starting", #""deadline""#)) == .starting)
        for reason in ["runtime_protocol", "session_authority_unavailable"] {
            #expect(verdict(3, receipt("incompatible", #""\#(reason)""#)) == .legacyEligible)
        }
        #expect(verdict(0, receipt("ready", "null", endpoint)) == .candidate)

        let uncertain: [(Int32, String)] = [
            (5, receipt("absent", #""deadline""#)),
            (6, receipt("draining", "null")),
            (4, receipt("inaccessible", #""authorization""#)),
            (4, receipt("inaccessible", #""profile_mismatch""#)),
            (7, receipt("inaccessible", #""ticket_unavailable""#)),
            (7, receipt("inaccessible", "null")),
            (7, receipt("conflict", "null")),
            (2, receipt("inaccessible", #""invalid_invocation""#)),
            (3, receipt("incompatible", #""unknown""#)),
            (0, receipt("absent", "null")),
            (5, receipt("ready", "null", endpoint)),
            (0, receipt("ready", #""deadline""#, endpoint)),
            (5, receipt("absent", "null", endpoint)),
            (0, receipt("ready", "null")),
            (5, #"{"state":"absent","endpoint":null}"#),
            (5, #"{"state":"absent","reason_code":null}"#),
            (5, #"{"state":"absent","reason_code":null,"endpoint":false}"#),
            (5, "not json"),
            (0, receipt("ready", "null", endpoint.replacingOccurrences(of: "127.0.0.1", with: "example.com"))),
            (
                0,
                receipt(
                    "ready", "null",
                    endpoint.replacingOccurrences(of: "authority_epoch\":1", with: "authority_epoch\":0"))
            ),
        ]
        for (exitCode, json) in uncertain {
            let result = verdict(exitCode, json)
            #expect(result == .indeterminate)
            #expect(!String(describing: result).contains(json))
            #expect(!String(describing: result).contains("127.0.0.1"))
        }
    }

    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "GatewayConnectionTests.\(UUID().uuidString)")!
    }

    @Test func validatesRemoteURLsAndPreservesProxyPrefixes() throws {
        let base = try GatewayConnectionSettings.normalizedURL("  https://EXAMPLE.com/hermes///  ")
        #expect(base.absoluteString == "https://example.com/hermes")
        #expect(
            try GatewayConnectionSettings.endpoint(base, "/api/status?profile=iris").absoluteString
                == "https://example.com/hermes/api/status?profile=iris")
        #expect(try GatewayConnectionSettings.normalizedURL("myhost:9119").absoluteString == "https://myhost:9119")
        for text in [
            "", "file:///tmp/token", "ftp://example.com", "https://user:password@example.com",
            "https://example.com?token=secret", "https://example.com#secret", "http://example.com:0",
            "http://example.com:70000",
        ] {
            #expect(throws: (any Error).self) { try GatewayConnectionSettings.normalizedURL(text) }
        }
    }

    @Test func requiresEncryptionOutsideLoopback() throws {
        for host in ["127.0.0.1", "localhost", "[::1]"] {
            #expect(try GatewayConnectionSettings.normalizedURL("http://\(host):9119/proxy").scheme == "http")
            #expect(try GatewayConnectionSettings.normalizedURL("\(host):9119").scheme == "http")
        }
        for host in ["example.com", "192.168.1.20", "localhost.evil.test", "127.0.0.1.evil.test", "[::]", "0.0.0.0"] {
            let url = URL(string: "http://\(host):9119")!
            #expect(throws: (any Error).self) { try GatewayConnectionSettings.normalizedURL(url.absoluteString) }
            #expect(throws: (any Error).self) { try HermesGateway.webSocketRequest(baseURL: url, credential: "secret") }
            #expect(throws: (any Error).self) { try GatewayConnectionSettings.endpoint(url, "/auth/native/token") }
        }
    }

    @Test func buildsAuthenticatedWebSocketsWithoutCorruptingCredentials() throws {
        let base = try GatewayConnectionSettings.normalizedURL("https://example.com/hermes")
        let credential = "token+with&characters=?#"
        let request = try HermesGateway.webSocketRequest(baseURL: base, credential: credential)
        let url = try #require(request.url)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "wss")
        #expect(parts.path == "/hermes/api/ws")
        #expect(parts.queryItems == [URLQueryItem(name: "token", value: credential)])
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(credential)")
        let ticket = try HermesGateway.webSocketRequest(baseURL: base, credential: credential, ticket: true)
        #expect(
            URLComponents(url: try #require(ticket.url), resolvingAgainstBaseURL: false)?.queryItems == [
                URLQueryItem(name: "ticket", value: credential)
            ])
        #expect(ticket.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func savesMetadataSeparatelyFromSecretsAndKeepsLaunchSettingsStable() async throws {
        let defaults = defaults()
        var secrets: [String: String] = [:]
        let store = GatewayConnectionStore(
            defaults: defaults, environment: [:], readToken: { secrets[$0] }, writeToken: { secrets[$0] = $1 })
        let launch = store.launchSettings
        var remote = GatewayConnectionSettings()
        remote.mode = .remote
        remote.remoteURL = "https://one.example/hermes/"
        remote.name = "Office"
        try await store.save(remote, token: "secret-token")
        #expect(store.selected.remoteURL == "https://one.example/hermes")
        #expect(secrets["https://one.example/hermes"] == "secret-token")
        #expect(store.launchSettings == launch)
        for value in defaults.dictionaryRepresentation().values {
            if let data = value as? Data { #expect(!String(decoding: data, as: UTF8.self).contains("secret-token")) }
        }
        try await store.save(remote, token: "")
        #expect(store.connections.count == 1)
        remote.remoteURL = "https://two.example"
        await #expect(throws: (any Error).self) { try await store.save(remote, token: "") }
        #expect(store.selected.remoteURL == "https://one.example/hermes")
        let restored = GatewayConnectionStore(
            defaults: defaults, environment: [:], readToken: { secrets[$0] }, writeToken: { secrets[$0] = $1 })
        #expect(restored.launchSettings == store.selected)
    }

    @Test func failedSecretWritesDoNotSwitchTheSavedBackend() async throws {
        let store = GatewayConnectionStore(
            defaults: defaults(), environment: [:], readToken: { _ in nil },
            writeToken: { _, _ in throw GatewayConnectionError.storage(-1) })
        var remote = GatewayConnectionSettings()
        remote.mode = .remote
        remote.remoteURL = "https://example.com"
        await #expect(throws: (any Error).self) { try await store.save(remote, token: "secret") }
        #expect(store.selected.mode == .local)
        #expect(store.connections.isEmpty)
    }

    @Test func startupOverridesAreReadOnlyAndCorruptSettingsFailClosed() async throws {
        let defaults = defaults()
        defaults.set(Data("broken".utf8), forKey: "gateway.connection")
        let broken = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(broken.error != nil)
        let overridden = GatewayConnectionStore(
            defaults: defaults,
            environment: [
                "HERMES_DESKTOP_REMOTE_URL": "https://example.com", "HERMES_DESKTOP_REMOTE_TOKEN": "startup-token",
            ])
        #expect(overridden.environmentOverride)
        #expect(overridden.launchSettings.mode == .remote)
        #expect(overridden.launchToken == "startup-token")
        #expect(overridden.error == nil)
        await #expect(throws: (any Error).self) { try await overridden.save(GatewayConnectionSettings(), token: "") }
    }

    @Test func pastedSSHDestinationsMatchSeparateFieldsAcrossTransports() throws {
        var pasted = GatewayConnectionSettings()
        pasted.mode = .ssh
        pasted.sshHost = "agent@node:2222"
        var fields = pasted
        fields.sshHost = "node"
        fields.sshPort = 2222
        fields.sshUser = "agent"
        #expect(try pasted.validated().endpoint == fields.endpoint)
        #expect(pasted.sshOptions == fields.sshOptions)
        #expect(pasted.sshOptions.suffix(4) == ["-p", "2222", "--", "agent@node"])
        pasted.sshHost = "agent@[fd00::1]:2022"
        #expect(pasted.sshOptions.suffix(4) == ["-p", "2022", "--", "agent@fd00::1"])
        pasted.sshPort = 2200
        pasted.sshUser = "alternate"
        #expect(pasted.sshOptions.suffix(4) == ["-p", "2200", "--", "alternate@fd00::1"])
        pasted.sshHost = "fd00::2"
        #expect(pasted.sshOptions.last == "alternate@fd00::2")
    }

    @Test func validatesSSHDestinationAndProfile() throws {
        var ssh = GatewayConnectionSettings()
        ssh.mode = .ssh
        ssh.sshHost = "user@my-host"
        #expect(try ssh.validated().sshHost == "user@my-host")
        for host in ["-oProxyCommand=bad", "host;bad", "host\ncommand", "ssh user@host"] {
            ssh.sshHost = host
            #expect(throws: (any Error).self) { try ssh.validated() }
        }
        ssh.sshHost = "host"
        ssh.sshPort = 70000
        #expect(throws: (any Error).self) { try ssh.validated() }
    }

    @Test func scopesBrowserCookiesToHostPathAndTransport() throws {
        let cookie = try #require(
            HTTPCookie(properties: [
                .name: "hermes_session_at", .value: "secret", .domain: "gateway.example.com", .path: "/hermes",
                .secure: "TRUE",
            ]))
        #expect(
            GatewayWebAuthentication.matches(cookie, url: URL(string: "https://gateway.example.com/hermes/api/status")!)
        )
        for text in [
            "https://other.example.com/hermes/api/status", "https://evilgateway.example.com/hermes",
            "https://gateway.example.com/hermes-other", "http://gateway.example.com/hermes",
        ] {
            #expect(!GatewayWebAuthentication.matches(cookie, url: URL(string: text)!))
        }
    }

    @Test func validatesCloudInventoryAndDoesNotEnableMalformedAgentURLs() throws {
        let agents = try GatewayConnectionModel.parseAgents([
            ["id": "one", "name": "Work", "status": "running", "dashboardUrl": "https://agent.example.com"],
            ["id": "two", "status": "provisioning", "dashboardUrl": "javascript:bad"],
        ])
        #expect(agents[0].dashboardURL == "https://agent.example.com")
        #expect(agents[1].dashboardURL == nil)
        #expect(throws: (any Error).self) { try GatewayConnectionModel.parseAgents([["id": "one"], ["id": "one"]]) }
    }

    @Test func verifiesPKCEAndRejectsForgedCallbacks() throws {
        #expect(
            GatewayNativeAuthentication.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(
            try GatewayNativeAuthentication.callbackCode("/callback?code=correct&state=expected", state: "expected")
                == "correct")
        for path in [
            "/callback?code=wrong&state=forged", "/callback?state=expected",
            "/callback?code=wrong&state=expected&error=denied", "/elsewhere?code=wrong&state=expected",
        ] {
            #expect(throws: (any Error).self) { try GatewayNativeAuthentication.callbackCode(path, state: "expected") }
        }
    }

    @Test func rejectedCallbacksDoNotExhaustTheListener() async throws {
        let callback = GatewayOAuthCallback(state: "expected-state")
        let base = try await callback.start()
        defer { callback.stop() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for index in 0..<12 {
            var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
            parts.queryItems = [
                URLQueryItem(name: "state", value: "forged-\(index)"), URLQueryItem(name: "code", value: "wrong"),
            ]
            // Rejected requests close without a response, but must release their slot.
            _ = try? await session.data(from: parts.url!)
        }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "state", value: "expected-state"), URLQueryItem(name: "code", value: "valid-code"),
        ]
        let (_, response) = try await session.data(from: parts.url!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try await callback.code() == "valid-code")
    }

    @Test func sharesRefreshRotationAndFencesSignOut() async throws {
        let base = URL(string: "https://gateway.example.com")!
        let expired = try GatewayNativeTokens([
            "access_token": "expired", "refresh_token": "refresh", "expires_at": 0, "provider": "nous",
        ])
        let secret = String(decoding: try JSONEncoder().encode(expired), as: UTF8.self)
        var calls = 0
        var writes = 0
        var release: CheckedContinuation<Void, Never>?
        let auth = GatewayNativeAuthentication(
            readSecret: { _ in secret }, writeSecret: { _, _ in writes += 1 }, removeSecret: { _ in },
            refreshTokens: { _, _ in
                calls += 1
                await withCheckedContinuation { release = $0 }
                return (
                    200,
                    [
                        "access_token": "fresh", "refresh_token": "rotated",
                        "expires_at": Date().timeIntervalSince1970 + 3600, "provider": "nous",
                    ]
                )
            })
        let first = Task { try await auth.accessToken(base) }
        while release == nil { await Task.yield() }
        let second = Task { try await auth.accessToken(base) }
        await Task.yield()
        release?.resume()
        release = nil
        #expect(try await first.value == "fresh")
        #expect(try await second.value == "fresh")
        #expect(calls == 1 && writes == 1)
        let refreshing = Task { try await auth.accessToken(base, force: true) }
        while release == nil { await Task.yield() }
        try await auth.signOut(base)
        release?.resume()
        release = nil
        do {
            _ = try await refreshing.value
            Issue.record("A refresh completed after sign-out")
        } catch {}
        #expect(writes == 1)
        #expect(try await !auth.hasSession(base))
    }

    @Test func renderConnectionSettings() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_SNAPSHOT_DIR"] else { return }
        let store = GatewayConnectionStore(defaults: defaults(), environment: [:])
        for mode in GatewayConnectionSettings.Mode.allCases {
            var settings = GatewayConnectionSettings()
            settings.mode = mode
            settings.name = mode.rawValue.capitalized
            settings.remoteURL = "https://gateway.example.com"
            settings.sshHost = "office"
            let tokenStore = GatewayConnectionStore(
                defaults: defaults(), environment: [:], readToken: { _ in "fake-for-render-only" },
                writeToken: { _, _ in })
            try await tokenStore.save(settings, token: "")
            let content = GatewayConnectionSettingsView(store: mode == .local ? store : tokenStore, onRestart: {})
                .padding(20).frame(width: 540).background(Color.dockCanvas).dockThemedRoot()
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: 540, height: host.fittingSize.height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("connection-\(mode.rawValue).png"))
            window.close()
        }
    }

    @Test func delayedCredentialReadCannotRestoreASignedOutSession() async throws {
        let base = URL(string: "https://example.com")!
        var release: CheckedContinuation<Void, Never>?
        let auth = GatewayNativeAuthentication(
            readSecret: { _ in
                await withCheckedContinuation { release = $0 }
                return "{\"access\":\"fixture\",\"refresh\":\"\",\"expiresAt\":4000000000,\"provider\":\"test\"}"
            }, writeSecret: { _, _ in }, removeSecret: { _ in })
        let reading = Task { try await auth.accessToken(base) }
        while release == nil { await Task.yield() }
        try await auth.signOut(base)
        release?.resume()
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(try await !auth.hasSession(base))
    }

    @Test func remoteTransportUsesTheProxyPrefixAndAuthenticatesBothProtocols() async throws {
        let fixture = try GatewayHTTPFixture()
        defer { fixture.stop() }
        var settings = GatewayConnectionSettings()
        settings.mode = .remote
        settings.remoteURL = "http://127.0.0.1:\(fixture.port)/proxy"
        let gateway = HermesGateway(connectionSettings: settings, sessionToken: "test+token&encoded=?")
        defer { gateway.close() }
        try await gateway.testConnection()
        let result = try await gateway.sendHTTP(
            "PUT", path: "/api/config", body: ["config": ["timezone": "Asia/Manila"]])
        #expect(result["saved"] as? String == "Asia/Manila")
        let capability = try await gateway.request("client.capabilities", params: ["server_requests": true])
        #expect(capability["ok"] as? Bool == true)
        let rpc = HermesControlRPC(client: gateway)
        let analytics = try await rpc.usageAnalytics(days: 30)
        #expect(analytics == Data(#"{ "period_days": 30, "daily": [] }"#.utf8))
        #expect(HermesGatewayVersion.label("0.20.6") == "Hermes 0.20.6")
        #expect(HermesGatewayVersion.label(nil) == "Version unavailable")
        let display = await HermesGatewayVersion.read(from: gateway)
        #expect(HermesGatewayVersion.label(display) == "Hermes 0.21.5+1913")
        let badType = await HermesGatewayVersion.read(from: gateway)
        #expect(HermesGatewayVersion.label(badType) == "Hermes 0.21.5")
        let blank = await HermesGatewayVersion.read(from: gateway)
        #expect(HermesGatewayVersion.label(blank) == "Hermes 0.21.5")
        let missing = await HermesGatewayVersion.read(from: gateway)
        #expect(HermesGatewayVersion.label(missing) == "Version unavailable")
        let refused = await HermesGatewayVersion.read(from: gateway)
        #expect(HermesGatewayVersion.label(refused) == "Version unavailable")
        let afterRefusal = try await gateway.request("client.capabilities", params: ["server_requests": true])
        #expect(afterRefusal["ok"] as? Bool == true)
        do {
            _ = try await rpc.usageAnalytics(days: 31)
            Issue.record("Unexpected analytics query succeeded")
        } catch HermesGateway.GatewayError.httpError(let status) {
            #expect(status == 404)
        }
        let rejected = HermesGateway(connectionSettings: settings, sessionToken: "wrong-token")
        defer { rejected.close() }
        do {
            try await rejected.testConnection()
            Issue.record("Wrong credentials passed the connection test")
        } catch {}
    }

    @Test func gatewayVersionReadsBypassCacheAfterReconnect() async throws {
        let fixture = try GatewayHTTPFixture()
        defer { fixture.stop() }
        var settings = GatewayConnectionSettings()
        settings.mode = .remote
        settings.remoteURL = "http://127.0.0.1:\(fixture.port)/proxy"
        let first = HermesGateway(connectionSettings: settings, sessionToken: "test+token&encoded=?")
        #expect(await HermesGatewayVersion.read(from: first) == "0.21.5+1913")
        first.close()
        let second = HermesGateway(connectionSettings: settings, sessionToken: "test+token&encoded=?")
        defer { second.close() }
        #expect(await HermesGatewayVersion.read(from: second) == "0.21.5")
    }

    @Test func gatewayVersionRowRejectsDelayedDisconnectedGatewayWithoutAffectingPeer() async throws {
        let slowFixture = try GatewayHTTPFixture(delayHealth: true)
        defer { slowFixture.stop() }
        let peerFixture = try GatewayHTTPFixture(displayVersion: "peer-version")
        defer { peerFixture.stop() }
        var slowSettings = GatewayConnectionSettings()
        slowSettings.mode = .remote
        slowSettings.remoteURL = "http://127.0.0.1:\(slowFixture.port)/proxy"
        var peerSettings = GatewayConnectionSettings()
        peerSettings.mode = .remote
        peerSettings.remoteURL = "http://127.0.0.1:\(peerFixture.port)/proxy"
        let slow = HermesGateway(connectionSettings: slowSettings, sessionToken: "test+token&encoded=?")
        let peer = HermesGateway(connectionSettings: peerSettings, sessionToken: "test+token&encoded=?")
        defer {
            slow.close()
            peer.close()
        }
        try await slow.connect()
        try await peer.connect()
        let oldIdentity = slow.connectionIdentity
        let delayed = Task { await HermesGatewayVersion.read(from: slow, connection: oldIdentity) }
        let waitURL = URL(string: "http://127.0.0.1:\(slowFixture.port)/proxy/api/wait-health")!
        let (waitStatus, _) = try await GatewayHTTP.requestData(
            waitURL, token: "test+token&encoded=?", signIn: false, authBase: nil, timeout: 10)
        try #require(waitStatus == 200)
        #expect(await HermesGatewayVersion.read(from: peer, connection: peer.connectionIdentity) == "peer-version")
        slow.close()
        let releaseURL = URL(string: "http://127.0.0.1:\(slowFixture.port)/proxy/api/release-health")!
        let (releaseStatus, _) = try await GatewayHTTP.requestData(
            releaseURL, token: "test+token&encoded=?", signIn: false, authBase: nil, timeout: 5)
        try #require(releaseStatus == 200)
        #expect(await delayed.value == nil)
        #expect(peer.isCurrentConnection(peer.connectionIdentity))
    }

    @Test func failedConnectReportsOfflineWithAReasonAndNoEndpointURL() async {
        var settings = GatewayConnectionSettings()
        settings.name = "Studio"
        settings.mode = .remote
        settings.remoteURL = "not a url"
        let gateway = HermesGateway(connectionSettings: settings, sessionToken: "token")
        defer { gateway.close() }
        var changes: [Bool] = []
        gateway.onConnectionChange = { changes.append($0) }
        await #expect(throws: (any Error).self) { try await gateway.connect() }
        #expect(changes == [false])
        #expect(gateway.lastFailure?.isEmpty == false)
        #expect(gateway.endpointDescription == "Remote · Studio")
    }
}

/// A real loopback HTTP/WS server keeps transport assertions independent of request builders.
private final class GatewayHTTPFixture {
    let process: Process
    let port: Int

    init(displayVersion: String = "0.21.5+1913", delayHealth: Bool = false) throws {
        process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", "-c", Self.server, displayVersion, delayHealth ? "1" : "0"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte[0] != 10 {
            line.append(byte)
        }
        guard let port = Int(String(decoding: line, as: UTF8.self)), (1...65535).contains(port) else {
            process.terminate()
            throw GatewayConnectionError.unavailable("Transport fixture did not start.")
        }
        self.port = port
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    private static let server = #"""
        import base64, hashlib, http.server, json, struct, sys, threading, urllib.parse
        TOKEN = 'test+token&encoded=?'
        health_started, health_release = threading.Event(), threading.Event()
        health_responses = iter([
            (200, {'version': '0.21.5', 'displayVersion': sys.argv[1]}),
            (200, {'version': '0.21.5', 'displayVersion': 42}),
            (200, {'version': '0.21.5', 'displayVersion': '  '}),
            (200, {'version': '', 'displayVersion': None}),
            (403, {'detail': 'health refused'}),
        ])
        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'
            def log_message(self, *args): pass
            def reply(self, code, payload):
                self.reply_bytes(code, json.dumps(payload).encode())
            def reply_bytes(self, code, data):
                self.send_response(code)
                self.send_header('Content-Type', 'application/json')
                if self.path == '/proxy/api/health': self.send_header('Cache-Control', 'public, max-age=3600')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers(); self.wfile.write(data)
            def read_exact(self, count):
                data = self.rfile.read(count)
                if len(data) != count: raise EOFError()
                return data
            def frame(self, opcode, payload):
                self.wfile.write(bytes([0x80 | opcode, len(payload)]) + payload)
                self.wfile.flush()
            def websocket(self):
                key = self.headers['Sec-WebSocket-Key']
                accept = base64.b64encode(hashlib.sha1((key+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()).decode()
                self.send_response(101); self.send_header('Upgrade', 'websocket'); self.send_header('Connection', 'Upgrade')
                self.send_header('Sec-WebSocket-Accept', accept); self.end_headers()
                try:
                    while True:
                        opcode, size = self.read_exact(2)
                        masked, length = size & 0x80, size & 127
                        if length == 126: length = struct.unpack('!H', self.read_exact(2))[0]
                        elif length == 127: length = struct.unpack('!Q', self.read_exact(8))[0]
                        mask = self.read_exact(4) if masked else None
                        payload = self.read_exact(length)
                        if mask: payload = bytes(v ^ mask[i % 4] for i, v in enumerate(payload))
                        if opcode & 15 == 8: return
                        if opcode & 15 == 9: self.frame(10, payload)
                        elif opcode & 15 == 1:
                            request = json.loads(payload)
                            self.frame(1, json.dumps({'jsonrpc':'2.0','id':request['id'],'result':{'ok': True}}).encode())
                except (EOFError, BrokenPipeError, ConnectionResetError): pass
            def do_GET(self):
                parsed = urllib.parse.urlparse(self.path)
                if self.headers.get('Authorization') != 'Bearer '+TOKEN:
                    return self.reply(401, {'detail': 'auth required'})
                if parsed.path == '/proxy/api/ws':
                    if urllib.parse.parse_qs(parsed.query).get('token') != [TOKEN]: return self.reply(401, {'detail':'bad WS auth'})
                    return self.websocket()
                if parsed.path == '/proxy/api/health':
                    if sys.argv[2] == '1':
                        health_started.set(); health_release.wait(15)
                    return self.reply(*next(health_responses))
                if parsed.path == '/proxy/api/wait-health':
                    return self.reply(200 if health_started.wait(5) else 504, {})
                if parsed.path == '/proxy/api/release-health':
                    health_release.set(); return self.reply(200, {})
                if parsed.path == '/proxy/api/status': return self.reply(200, {'version':'fixture'})
                if parsed.path == '/proxy/api/analytics/usage' and parsed.query == 'days=30':
                    return self.reply_bytes(200, b'{ "period_days": 30, "daily": [] }')
                self.reply(404, {'detail': 'unexpected path'})
            def do_PUT(self):
                data = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if self.path != '/proxy/api/config' or self.headers.get('Authorization') != 'Bearer '+TOKEN:
                    return self.reply(403, {'detail': 'bad write'})
                self.reply(200, {'saved': data['config']['timezone']})
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        print(server.server_port, flush=True)
        server.serve_forever()
        """#
}
