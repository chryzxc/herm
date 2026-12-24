import Foundation
import Testing

@testable import Herm

@MainActor
struct NativeCompactionGatewayTests {
    @Test func siblingProfileUsesScopedMutation() async throws {
        let (peer, output, port) = try LocalGatewayOwnerFixture.startPeer("compact")
        defer { if peer.isRunning { peer.terminate() } }
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
            .appendingPathComponent("herm-391-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("hermes")
        let source = #"""
            #!/usr/bin/python3
            import base64, json, os, sys
            args = sys.argv[1:]
            profile = args[1] if args[:1] == ['-p'] else 'default'
            args = args[2:] if args[:1] == ['-p'] else args
            receipt = json.loads(base64.b64decode(os.environ['RECEIPT']))
            receipt['endpoint']['control_home'] = '/scratch/control'
            if args == ['gateway', '--help']:
                print('attach available')
            elif args == ['config', 'path']:
                print('/scratch/' + profile + '/config.yaml')
            elif args[:2] == ['gateway', 'attach']:
                receipt['endpoint']['profile_id'] = '/scratch/' + profile
                print(json.dumps(receipt))
            elif args[:2] == ['gateway', 'tickets']:
                print(json.dumps({'type':'hello', 'protocol':1, 'endpoint':receipt['endpoint']}), flush=True)
                for line in sys.stdin:
                    frame = json.loads(line)
                    if frame['purpose'] == 'interactive':
                        ticket = 'synthetic'
                    else:
                        assert frame['profile'] == 'second' and frame['purpose'] == 'native-http'
                        ticket = 'fixture-read'
                    print(json.dumps({'id':frame['id'], 'ok':True, 'ticket':ticket}), flush=True)
            else:
                sys.exit(2)
            """#
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port)
        let cli = HermesLocalGatewayAttach.CLI(
            executable: script.path, environment: ["RECEIPT": receipt.base64EncodedString()], profile: "default")
        let ownerPath = try await cli.expectedAuthority()
        let ownerReply = try await cli.capture(HermesLocalGatewayAttach.arguments(profile: nil))
        let owner = try #require(
            HermesLocalGatewayAttach.grant(
                exitCode: ownerReply.code, output: ownerReply.data, expectedProfileAuthority: ownerPath))
        let sibling = try await cli.siblingEndpoint("second", owner: owner.endpoint)
        #expect(sibling.profileID == "/scratch/second")
        let gateway = HermesGateway(connectionSettings: GatewayConnectionSettings(), localCLI: cli)
        defer { gateway.close() }
        let result = try await gateway.request(
            "session.compress", params: ["session_id": "bot_tip", "profile": "second", "focus_topic": "decisions"])
        #expect(result["status"] as? String == "compressed")
        gateway.close()
        let outputText = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        peer.waitUntilExit()
        #expect(peer.terminationStatus == 0)
        #expect(outputText.contains("compact=1"))
    }

    /// Every sidebar refresh asks for each bot, so a check that expired between refreshes
    /// started two Hermes processes per bot every time.
    @Test func siblingProfileIsCheckedOncePerConnectionUntilARequestFails() async throws {
        let (peer, _, port) = try LocalGatewayOwnerFixture.startPeer("siblings")
        defer { if peer.isRunning { peer.terminate() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("herm-sibling-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("hermes")
        let log = root.appendingPathComponent("checks")
        let source = #"""
            #!/usr/bin/python3
            import base64, json, os, sys
            profile, args = sys.argv[2], sys.argv[3:]
            receipt = json.loads(base64.b64decode(os.environ['RECEIPT']))
            receipt['endpoint']['control_home'] = '/scratch/control'
            if args == ['gateway', '--help']:
                print('attach available')
            elif args == ['config', 'path']:
                print('/scratch/' + profile + '/config.yaml')
            elif args[:2] == ['gateway', 'attach']:
                if profile == 'second':
                    with open(os.environ['CHECKS'], 'a') as log: log.write('x')
                receipt['endpoint']['profile_id'] = '/scratch/' + profile
                print(json.dumps(receipt))
            elif args[:2] == ['gateway', 'tickets']:
                print(json.dumps({'type':'hello', 'protocol':1, 'endpoint':receipt['endpoint']}), flush=True)
                for line in sys.stdin:
                    print(json.dumps({'id':json.loads(line)['id'], 'ok':True, 'ticket':'synthetic'}), flush=True)
            else:
                sys.exit(2)
            """#
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port).base64EncodedString()
        let cli = HermesLocalGatewayAttach.CLI(
            executable: script.path, environment: ["RECEIPT": receipt, "CHECKS": log.path], profile: "default")
        let gateway = HermesGateway(connectionSettings: GatewayConnectionSettings(), localCLI: cli)
        defer { gateway.close() }
        func checks() -> Int { (try? Data(contentsOf: log).count) ?? 0 }

        _ = try await gateway.request("session.list", params: ["profile": "second"])
        #expect(checks() == 1)
        // Longer than the five seconds a check used to last.
        try await Task.sleep(for: .seconds(5.2))
        await #expect(throws: (any Error).self) {
            _ = try await gateway.request("session.list", params: ["profile": "second"])
        }
        #expect(checks() == 1)
        _ = try await gateway.request("session.list", params: ["profile": "second"])
        #expect(checks() == 2)
    }

    @Test(arguments: ["compact", "compact-mismatch"])
    func scopedSnapshotAndMutation(mode: String) async throws {
        let (peer, output, port) = try LocalGatewayOwnerFixture.startPeer(mode)
        defer { if peer.isRunning { peer.terminate() } }
        let receipt = try LocalGatewayOwnerFixture.receipt(port: port)
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        var grants = 0
        let gateway = HermesGateway(
            connectionSettings: GatewayConnectionSettings(),
            nativeStaging: .init(
                profile: "second", expectedProfileAuthority: authority, discover: { (0, receipt) }, onLegacyStart: {},
                httpTicket: { launch, endpoint, route in
                    #expect(launch == "second" && endpoint.profileID == "/scratch/default" && route == "second")
                    grants += 1
                    return "fixture-read"
                }))
        let params: [String: Any] = ["session_id": "bot_tip", "profile": "second", "focus_topic": "decisions"]
        if mode == "compact" {
            let result = try await gateway.request("session.compress", params: params)
            #expect(result["status"] as? String == "compressed")
        } else {
            await #expect(throws: (any Error).self) {
                _ = try await gateway.request("session.compress", params: params)
            }
        }
        #expect(grants == 1)
        gateway.close()
        let outputText = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        peer.waitUntilExit()
        #expect(peer.terminationStatus == 0)
        #expect(outputText.contains("compact=1"))
    }
}
