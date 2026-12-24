import Foundation

@testable import Herm

/// Disposable peer and explicitly configured real-owner test helpers.
enum LocalGatewayOwnerFixture {
    enum IsolationError: Error { case invalidConfiguration, unavailable }

    struct IsolatedOwner {
        let executable: String
        let environment: [String: String]
        let profile: String
        let expectedProfileAuthority: HermesLocalGatewayAttach.ExpectedProfileAuthority

        var cli: HermesLocalGatewayAttach.CLI {
            .init(executable: executable, environment: environment, profile: profile)
        }

        static func configured(_ values: [String: String]) throws -> Self {
            guard values["HERM_TEST_OWNER_ISOLATED"] == "yes",
                let rootPath = values["HERM_TEST_OWNER_ROOT"], rootPath.hasPrefix("/"),
                let homePath = values["HERM_TEST_OWNER_HOME"], homePath.hasPrefix("/"),
                let hermesPath = values["HERM_TEST_OWNER_HERMES_HOME"], hermesPath.hasPrefix("/"),
                let binPath = values["HERM_TEST_OWNER_BIN"], binPath.hasPrefix("/"), !binPath.contains(":"),
                let profile = values["HERM_TEST_OWNER_PROFILE"],
                let expected = values["HERM_TEST_OWNER_EXPECTED_PROFILE_ID"],
                let authority = HermesLocalGatewayAttach.ExpectedProfileAuthority(expected),
                profile.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]*$"#, options: .regularExpression) != nil
            else { throw IsolationError.invalidConfiguration }
            func canonical(_ path: String) -> String {
                URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            }
            let root = canonical(rootPath)
            let home = canonical(homePath)
            let hermes = canonical(hermesPath)
            let bin = canonical(binPath)
            let userHome = canonical(NSHomeDirectory())
            let liveHermes = userHome + "/.hermes"
            let fileManager = FileManager.default
            var isDirectory: ObjCBool = false
            guard root != "/", root != userHome, !userHome.hasPrefix(root + "/"), root != liveHermes,
                !root.hasPrefix(liveHermes + "/") || root.contains("/cache/scratch/"),
                home.hasPrefix(root + "/"), hermes.hasPrefix(root + "/"),
                fileManager.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue,
                fileManager.fileExists(atPath: home, isDirectory: &isDirectory), isDirectory.boolValue,
                fileManager.fileExists(atPath: hermes, isDirectory: &isDirectory), isDirectory.boolValue,
                fileManager.isExecutableFile(atPath: bin + "/hermes")
            else { throw IsolationError.invalidConfiguration }
            return Self(
                executable: bin + "/hermes",
                environment: [
                    "HOME": home, "HERMES_HOME": hermes, "PATH": bin + ":/usr/bin:/bin",
                    "PYTHONDONTWRITEBYTECODE": "1", "HERMES_DISABLE_LAZY_INSTALLS": "1",
                ],
                profile: profile, expectedProfileAuthority: authority)
        }

        func grant() async throws -> HermesLocalProcessOutput {
            let result = try await cli.capture(HermesLocalGatewayAttach.arguments(profile: nil))
            guard
                HermesLocalGatewayAttach.grant(
                    exitCode: result.code, output: result.data, expectedProfileAuthority: expectedProfileAuthority)
                    != nil
            else { throw IsolationError.unavailable }
            return result
        }
    }

    static let peer = #"""
        import base64, hashlib, json, socket, struct, sys, time
        mode = sys.argv[1]
        profile = sys.argv[2]
        s = socket.socket()
        s.settimeout(25)
        s.bind(('127.0.0.1', 0))
        s.listen(1)
        host, port = s.getsockname()
        assert host == '127.0.0.1' and port > 0
        print(port, flush=True)
        if mode == 'predial':
            s.settimeout(1)
            try:
                c, _ = s.accept()
                c.close()
                print('socket=1', flush=True)
            except socket.timeout:
                print('socket=0', flush=True)
            s.close()
            sys.exit(0)
        c, _ = s.accept()
        c.settimeout(25)
        data = b''
        while b'\r\n\r\n' not in data:
            b = c.recv(4096)
            if not b: raise RuntimeError('short upgrade')
            data += b
            if len(data) > 16384: raise RuntimeError('large upgrade')
        lines = data.decode('ascii').split('\r\n')
        assert lines[0] == 'GET /api/ws HTTP/1.1'
        headers = dict(line.split(': ', 1) for line in lines[1:] if ': ' in line)
        headers = {k.lower(): v for k, v in headers.items()}
        assert 'authorization' not in headers and 'cookie' not in headers
        assert headers['sec-websocket-protocol'].replace(' ', '') == 'hermes-gateway-v1,hermes-gateway-ticket.synthetic'
        accept = base64.b64encode(hashlib.sha1((headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()).decode()
        response = 'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ' + accept + '\r\n'
        if mode != 'missing': response += 'Sec-WebSocket-Protocol: ' + ('hermes-gateway-ticket.synthetic' if mode == 'wrong' else 'hermes-gateway-v1') + '\r\n'
        c.sendall((response + '\r\n').encode())
        def exact(n):
            result = b''
            while len(result) < n:
                chunk = c.recv(n - len(result))
                if not chunk: raise EOFError()
                result += chunk
            return result
        def read_frame():
            first = c.recv(1)
            if not first: return None, b''
            second = exact(1)[0]
            length = second & 127
            if length == 126: length = struct.unpack('!H', exact(2))[0]
            if not second & 128 or length > 4096: raise RuntimeError('bad frame')
            mask, body = exact(4), exact(length)
            return first[0] & 15, bytes(b ^ mask[i % 4] for i, b in enumerate(body))
        def read_non_ping():
            while True:
                opcode, body = read_frame()
                if opcode != 9: return opcode, body
                if mode != 'stall': c.sendall(bytes([138, len(body)]) + body)
        try:
            if mode not in ('wrong', 'missing'):
                ready = json.dumps({'jsonrpc': '2.0', 'method': 'event', 'params': {'type': 'gateway.ready', 'payload': {'session_authority': mode != 'no-authority'}}}, separators=(',', ':')).encode()
                c.sendall(bytes([129, len(ready)]) + ready)
            opcode, body = read_non_ping()
            if mode in ('wrong', 'missing', 'no-authority'):
                assert opcode in (None, 8)
                print('rpc=0', flush=True)
            else:
                assert opcode == 1
                frame = json.loads(body)
                assert frame == {'jsonrpc': '2.0', 'id': frame['id'], 'method': 'runtime.describe', 'params': {}}
                caps = ['durable-admission-v1', 'event-replay-v1', 'session-transcript-v1']
                if mode.startswith('missing-cap-'): caps.remove(mode[len('missing-cap-'):])
                if mode == 'slow-mismatch': time.sleep(2)
                result = {'instance_id': 'other' if mode in ('mismatch', 'slow-mismatch') else 'fixture-owner', 'profile_id': profile, 'authority_epoch': 2 if mode == 'epoch-mismatch' else 1, 'capabilities': caps}
                result['session_create'] = {'sources': ['tui'] if mode == 'no-gui' else ['gui', 'tui']}
                payload = json.dumps({'jsonrpc': '2.0', 'id': frame['id'], 'result': result}, separators=(',', ':')).encode()
                c.sendall(bytes([129, 126]) + struct.pack('!H', len(payload)) + payload)
                print('rpc=1', flush=True)
                if mode == 'chat':
                    for method in ('session.create', 'prompt.submit'):
                        opcode, body = read_non_ping()
                        assert opcode == 1
                        request = json.loads(body)
                        assert request['method'] == method
                        params = request['params']
                        if method == 'session.create':
                            assert params['source'] == 'gui' and params['request_id'] == 'draft-1'
                            assert params['cwd'] == '/work'
                            result = {'session_id': 'fixture-session', 'authority_epoch': 1, 'info': {}, 'subscription_id': 'sub', 'replay_epoch': 'epoch', 'last_sequence': 0, 'revision': 1, 'execution_generation': 0, 'pending': [], 'prompts': []}
                        else:
                            assert params['session_id'] == 'fixture-session'
                            assert params['text'].split('\n\n<herm-simulator-preference>', 1)[0] == 'hello'
                            assert params['submission_id']
                            result = {'ref': {'session_id': 'fixture-session', 'profile_id': profile}, 'admission_id': 'admission-1', 'status': 'started', 'authority_epoch': 1}
                        payload = json.dumps({'jsonrpc': '2.0', 'id': request['id'], 'result': result}, separators=(',', ':')).encode()
                        header = bytes([129, len(payload)]) if len(payload) < 126 else bytes([129, 126]) + struct.pack('!H', len(payload))
                        c.sendall(header + payload)
                    print('chat=2', flush=True)
                if mode in ('compact', 'compact-mismatch'):
                    with s.accept()[0] as http:
                        http.settimeout(5)
                        raw = b''
                        while b'\r\n\r\n' not in raw:
                            part = http.recv(4096)
                            if not part or len(raw) > 16384: raise RuntimeError('bad read')
                            raw += part
                        lines = raw.decode('ascii').split('\r\n')
                        headers = dict((k.lower(), v.strip()) for k, v in (line.split(':', 1) for line in lines[1:] if ':' in line))
                        assert lines[0] == 'GET /api/sessions/bot_tip/mutation-snapshot?profile=second HTTP/1.1'
                        assert headers.get('x-hermes-gateway-ticket') == 'fixture-read'
                        body = json.dumps({'exists': True, 'session_id': 'bot_tip', 'runtime_revision': 7, 'runtime_generation': 3}).encode()
                        http.sendall(f'HTTP/1.1 200 OK\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode() + body)
                    opcode, body = read_non_ping()
                    assert opcode == 1
                    request = json.loads(body)
                    params = request['params']
                    assert request['method'] == 'session.mutate'
                    assert params['session_id'] == 'bot_tip' and params['profile'] == 'second'
                    assert params['operation'] == 'compress' and params['payload'] == {'focus': 'decisions'}
                    assert params['expected_revision'] == 7 and params['expected_generation'] == 3 and params['request_id']
                    result = {'session_id': 'other' if mode == 'compact-mismatch' else 'bot_tip', 'operation': 'compress', 'revision': 8}
                    payload = json.dumps({'jsonrpc': '2.0', 'id': request['id'], 'result': result}, separators=(',', ':')).encode()
                    header = bytes([129, len(payload)]) if len(payload) < 126 else bytes([129, 126]) + struct.pack('!H', len(payload))
                    c.sendall(header + payload)
                    print('compact=1', flush=True)
                if mode == 'http-reads':
                    for i in (1, 2, 3, 4):
                        with s.accept()[0] as http:
                            http.settimeout(5)
                            raw = b''
                            while b'\r\n\r\n' not in raw:
                                part = http.recv(4096)
                                if not part or len(raw) > 16384: raise RuntimeError('bad read')
                                raw += part
                            lines = raw.decode('ascii').split('\r\n')
                            headers = dict((k.lower(), v.strip()) for k, v in (line.split(':', 1) for line in lines[1:] if ':' in line))
                            assert headers.get('x-hermes-gateway-ticket') == 'fixture-read-' + str(i)
                            assert not ({'authorization', 'cookie'} & set(headers))
                            assert ['profile=second&archived=only', 'GET /api/profiles HTTP', 'recents_profile=second', 'recents_profile=parked'][i-1] in lines[0]
                            row = {'id': 'stored', 'profile': 'second', 'archived': True}
                            body = json.dumps([{'sessions': [row], 'total': 1}, {'profiles': [{'name': 'second'}, {'name': 'parked'}]}, {'recents': {'sessions': [row]}}, {'detail': 'profile_scope_mismatch'}][i-1]).encode()
                            status = '403 Forbidden' if i == 4 else '200 OK'
                            http.sendall(f'HTTP/1.1 {status}\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode() + body)
                if mode == 'siblings':
                    for reply in ({'result': {'sessions': []}}, {'error': {'code': -32000, 'message': 'refused'}}, {'result': {'sessions': []}}):
                        opcode, body = read_non_ping()
                        assert opcode == 1
                        frame = json.loads(body)
                        assert frame['method'] == 'session.list' and frame['params']['profile'] == 'second'
                        payload = json.dumps({'jsonrpc': '2.0', 'id': frame['id'], **reply}, separators=(',', ':')).encode()
                        c.sendall(bytes([129, len(payload)]) + payload)
                if mode.startswith('list'):
                    for index in range(2 if mode == 'list' else 1):
                        opcode, body = read_non_ping()
                        assert opcode == 1
                        frame = json.loads(body)
                        params = {'scope': 'stored', 'limit': 2}
                        if index: params['cursor'] = 'opaque-next'
                        assert frame == {'jsonrpc': '2.0', 'id': frame['id'], 'method': 'session.list', 'params': params}
                        if mode == 'list-refused':
                            reply = {'error': {'code': -32000, 'message': 'permission denied'}}
                        elif mode == 'list-malformed':
                            reply = {'result': {'scope': 'stored', 'sessions': []}}
                        else:
                            rows = [{'session_id': 'tip', 'id': 'root', 'title': 'First', 'source': 'cli', 'started_at': 1.5, 'message_count': 7, 'running': False, 'resolved_id': 'tip'}, {'session_id': 'second', 'id': 'second', 'title': 'Second', 'source': None, 'started_at': None, 'message_count': 3, 'running': False}] if not index else []
                            reply = {'result': {'scope': 'stored', 'sessions': rows, 'next_cursor': 'opaque-next' if not index else None}}
                        payload = json.dumps({'jsonrpc': '2.0', 'id': frame['id'], **reply}, separators=(',', ':')).encode()
                        header = bytes([129, len(payload)]) if len(payload) < 126 else bytes([129, 126]) + struct.pack('!H', len(payload))
                        c.sendall(header + payload)
                    print('lists=' + str(index + 1), flush=True)
                # The client may close cleanly or reset; either ends the session.
                try:
                    opcode, _ = read_non_ping()
                    if mode in ('compact', 'compact-mismatch'): assert opcode in (None, 8)
                except (OSError, EOFError): pass
        finally:
            c.close()
            s.close()
        """#

    static func startPeer(_ mode: String, profile: String = "/scratch/default") throws -> (Process, Pipe, Int) {
        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", "-", mode, profile]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        input.fileHandleForWriting.write(Data(peer.utf8))
        try input.fileHandleForWriting.close()
        var bytes = Data()
        while bytes.count < 16 {
            let byte = output.fileHandleForReading.readData(ofLength: 1)
            guard !byte.isEmpty else { throw CocoaError(.fileReadUnknown) }
            if byte == Data([10]) { break }
            bytes.append(byte)
        }
        guard let port = Int(String(decoding: bytes, as: UTF8.self)), (1...65535).contains(port)
        else { throw CocoaError(.fileReadCorruptFile) }
        return (process, output, port)
    }

    static func receipt(port: Int, profile: String = "/scratch/default") throws -> Data {
        let object: [String: Any] = [
            "state": "ready", "reason_code": NSNull(),
            "endpoint": [
                "profile_id": profile, "instance_id": "fixture-owner", "authority_epoch": 1,
                "runtime_protocol": 1, "api_origin": "http://127.0.0.1:\(port)", "supervisor": "none",
                "capabilities": ["session-authority-v1", "durable-admission-v1", "event-replay-v1"],
            ],
            "url": "ws://127.0.0.1:\(port)/api/ws", "protocol": "hermes-gateway-v1",
            "protocols": ["hermes-gateway-v1", "hermes-gateway-ticket.synthetic"], "ticket": "synthetic",
        ]
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func exercisePipe() async throws -> Bool {
        let json = #"{"state":"absent","reason_code":null,"endpoint":null}"#
        let result = try await HermesLocalProcess.captureInMemory(
            "/usr/bin/printf", arguments: ["%s", json], timeout: 2, environment: [:])
        guard result.code == 0, result.data == Data(json.utf8),
            HermesLocalGatewayAttach.verdict(exitCode: 5, output: result.data) == .absent
        else { return false }
        do {
            _ = try await HermesLocalProcess.captureInMemory(
                "/usr/bin/printf", arguments: ["%s", json], timeout: 2, environment: [:], maxOutputBytes: 4)
            return false
        } catch HermesLocalProcessError.limit {}
        do {
            _ = try await HermesLocalProcess.captureInMemory(
                "/bin/sleep", arguments: ["2"], timeout: 0.05, environment: [:])
            return false
        } catch HermesLocalProcessError.limit {}
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sleep")
        owner.arguments = ["10"]
        try owner.run()
        defer {
            if owner.isRunning { owner.terminate() }
            owner.waitUntilExit()
        }
        let capture = Task {
            try await HermesLocalProcess.captureInMemory(
                "/bin/sleep", arguments: ["5"], timeout: 6, environment: [:])
        }
        try await Task.sleep(for: .milliseconds(100))
        capture.cancel()
        do {
            _ = try await capture.value
            return false
        } catch is CancellationError {}
        guard owner.isRunning else { return false }
        return true
    }
}

#if LOCAL_GATEWAY_FIXTURE_STANDALONE
    @main
    struct LocalGatewayFixtureRunner {
        static func main() async throws {
            guard try await LocalGatewayOwnerFixture.exercisePipe() else { fatalError("Pipe fixture failed") }
            print("Pipe fixture passed")
        }
    }
#endif
