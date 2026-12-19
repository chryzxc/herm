import Darwin
import Foundation

enum HermesLocalProcessError: Error { case limit, unavailable, unsupported }

/// All access to the cancellation flag and waiter is serialized by lock.
final class HermesLocalProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var waiter: DispatchSemaphore?
    func cancel() {
        lock.withLock {
            cancelled = true
            waiter?.signal()
        }
    }
    var isCancelled: Bool {
        lock.withLock { cancelled }
    }
    func setWaiter(_ waiter: DispatchSemaphore?) {
        lock.withLock {
            self.waiter = waiter
            if cancelled { waiter?.signal() }
        }
    }
}
struct HermesLocalProcessOutput {
    let data: Data
    let code: Int32
    var diagnostic: String? = nil
}

enum HermesLocalProcess {
    /// Credential-bearing replies stay separate from optional, redacted stderr diagnostics.
    static func captureInMemory(
        _ executable: String, arguments: [String], timeout: TimeInterval,
        environment: [String: String], maxOutputBytes: Int = 256 * 1_024, input: Data = Data(),
        capturesDiagnostic: Bool = false
    ) async throws -> HermesLocalProcessOutput {
        let cancellation = HermesLocalProcessCancellation()
        let deadline = Date.now.addingTimeInterval(timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(
                        with: Result {
                            try runInMemory(
                                executable, arguments: arguments, environment: environment, deadline: deadline,
                                maxOutputBytes: maxOutputBytes, cancellation: cancellation, input: input,
                                capturesDiagnostic: capturesDiagnostic)
                        })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func runInMemory(
        _ executable: String, arguments: [String], environment: [String: String], deadline: Date,
        maxOutputBytes: Int, cancellation: HermesLocalProcessCancellation, input: Data, capturesDiagnostic: Bool
    ) throws -> HermesLocalProcessOutput {
        guard !cancellation.isCancelled else { throw CancellationError() }
        guard deadline > .now, maxOutputBytes > 0 else { throw HermesLocalProcessError.limit }
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw HermesLocalProcessError.unavailable }
        defer {
            close(descriptors[0])
            if descriptors[1] >= 0 { close(descriptors[1]) }
        }
        var errors: [Int32] = [-1, -1]
        if capturesDiagnostic {
            guard pipe(&errors) == 0 else { throw HermesLocalProcessError.unavailable }
        }
        defer { for descriptor in errors where descriptor >= 0 { close(descriptor) } }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)
        // A bounded request fits in an empty pipe before spawning; EOF ends a one-request broker.
        var requestPipe: [Int32] = [-1, -1]
        defer { for descriptor in requestPipe where descriptor >= 0 { close(descriptor) } }
        if input.isEmpty {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        } else {
            guard input.count <= 512, pipe(&requestPipe) == 0 else { throw HermesLocalProcessError.limit }
            let sent = input.withUnsafeBytes { write(requestPipe[1], $0.baseAddress, $0.count) }
            guard sent == input.count else { throw HermesLocalProcessError.unavailable }
            close(requestPipe[1])
            requestPipe[1] = -1
            posix_spawn_file_actions_adddup2(&actions, requestPipe[0], STDIN_FILENO)
            posix_spawn_file_actions_addclose(&actions, requestPipe[0])
        }
        if capturesDiagnostic {
            posix_spawn_file_actions_adddup2(&actions, errors[1], STDERR_FILENO)
            posix_spawn_file_actions_addclose(&actions, errors[0])
            posix_spawn_file_actions_addclose(&actions, errors[1])
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, descriptors[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, descriptors[0])
        posix_spawn_file_actions_addclose(&actions, descriptors[1])
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let env = environment.sorted { $0.key < $1.key }.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            for pointer in argv { if let pointer { free(pointer) } }
            for pointer in env { if let pointer { free(pointer) } }
        }
        var pid: pid_t = 0
        let spawned = argv.withUnsafeBufferPointer { args in
            env.withUnsafeBufferPointer { vars in
                posix_spawn(&pid, executable, &actions, &attributes, args.baseAddress!, vars.baseAddress!)
            }
        }
        guard spawned == 0 else { throw HermesLocalProcessError.unsupported }
        close(descriptors[1])
        descriptors[1] = -1
        if capturesDiagnostic {
            close(errors[1])
            errors[1] = -1
        }
        guard fcntl(descriptors[0], F_SETFL, O_NONBLOCK) != -1,
            !capturesDiagnostic || fcntl(errors[0], F_SETFL, O_NONBLOCK) != -1
        else {
            kill(-pid, SIGKILL)
            while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
            throw HermesLocalProcessError.unavailable
        }
        var data = Data()
        var status: Int32 = 0
        var exited = false
        var eof = false
        var errorEOF = !capturesDiagnostic
        var diagnosticBytes = Data()
        defer {
            if !exited {
                kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            }
        }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while !exited || !eof || !errorEOF {
            if cancellation.isCancelled { throw CancellationError() }
            guard Date.now < deadline else { throw HermesLocalProcessError.limit }
            if !eof {
                let count = read(descriptors[0], &buffer, buffer.count)
                if count > 0 {
                    guard count <= maxOutputBytes - data.count else { throw HermesLocalProcessError.limit }
                    data.append(contentsOf: buffer[..<count])
                } else if count == 0 {
                    eof = true
                } else if errno != EAGAIN && errno != EINTR {
                    throw HermesLocalProcessError.unavailable
                }
            }
            if !errorEOF {
                let count = read(errors[0], &buffer, buffer.count)
                if count > 0 {
                    diagnosticBytes.append(contentsOf: buffer.prefix(min(count, 8192 - diagnosticBytes.count)))
                } else if count == 0 {
                    errorEOF = true
                } else if errno != EAGAIN && errno != EINTR {
                    throw HermesLocalProcessError.unavailable
                }
            }
            if !exited {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid {
                    exited = true
                } else if result < 0 && errno != EINTR {
                    throw HermesLocalProcessError.unavailable
                }
            }
            if !exited || !eof || !errorEOF { usleep(10_000) }
        }
        guard status & 0x7f == 0 else { throw HermesLocalProcessError.unavailable }
        let diagnostic = HermesDiagnosticsService.safeSummary(String(decoding: diagnosticBytes, as: UTF8.self))
        return HermesLocalProcessOutput(
            data: data, code: (status >> 8) & 0xff, diagnostic: diagnostic.isEmpty ? nil : diagnostic)
    }

    static func capture(
        _ executable: String, arguments: [String], timeout: TimeInterval,
        environment: [String: String] = ProcessInfo.processInfo.environment, capturesDiagnostic: Bool = false
    ) async throws -> HermesLocalProcessOutput {
        let cancellation = HermesLocalProcessCancellation()
        let deadline = Date.now.addingTimeInterval(timeout)
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "herm-process-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: root) }
                return try run(
                    executable, arguments: arguments, environment: environment,
                    root: root, deadline: deadline, maxBytes: 4 * 1_024 * 1_024, cancellation: cancellation,
                    capturesDiagnostic: capturesDiagnostic)
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// A process group lets cancellation terminate the command and its children.
    static func run(
        _ executable: String, arguments: [String], environment: [String: String], root: URL, deadline: Date,
        maxBytes: Int, cancellation: HermesLocalProcessCancellation, maxOutputBytes: Int = 2 * 1_024 * 1_024,
        capturesDiagnostic: Bool = false
    ) throws -> HermesLocalProcessOutput {
        if cancellation.isCancelled { throw CancellationError() }
        guard Date.now < deadline else { throw HermesLocalProcessError.limit }
        let output = root.appendingPathComponent("process-output")
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, output.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        // stderr is separate so progress or diagnostics cannot be mistaken for machine-readable output.
        let stderr = root.appendingPathComponent("process-error")
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, stderr.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let env = environment.sorted { $0.key < $1.key }.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer {
            for pointer in argv { if let pointer { free(pointer) } }
            for pointer in env { if let pointer { free(pointer) } }
        }
        var pid: pid_t = 0
        let spawned = argv.withUnsafeBufferPointer { args in
            env.withUnsafeBufferPointer { vars in
                posix_spawn(&pid, executable, &actions, &attributes, args.baseAddress!, vars.baseAddress!)
            }
        }
        guard spawned == 0 else { throw HermesLocalProcessError.unsupported }
        let wake = DispatchSemaphore(value: 0)
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        exit.setEventHandler { wake.signal() }
        exit.activate()
        cancellation.setWaiter(wake)
        defer {
            cancellation.setWaiter(nil)
            exit.cancel()
        }
        var status: Int32 = 0
        var failure: Error?
        var nextSizeCheck = Date.distantPast
        while true {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                failure = HermesLocalProcessError.unavailable
                break
            }
            if cancellation.isCancelled {
                failure = CancellationError()
            } else if Date.now >= deadline {
                failure = HermesLocalProcessError.limit
            } else if Date.now >= nextSizeCheck {
                nextSizeCheck = .now.addingTimeInterval(0.1)
                if allocatedBytes(root) > maxBytes || fileBytes(output) > maxOutputBytes
                    || fileBytes(stderr) > maxOutputBytes
                {
                    failure = HermesLocalProcessError.limit
                }
            }
            if failure != nil {
                kill(-pid, SIGTERM)
                usleep(50_000)
                kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                break
            }
            // Exit and cancellation wake immediately. Only the size and time budgets need a timed check.
            let nextCheck = min(nextSizeCheck, deadline)
            _ = wake.wait(timeout: .now() + max(0, nextCheck.timeIntervalSinceNow))
        }
        if let failure { throw failure }
        if cancellation.isCancelled { throw CancellationError() }
        guard status & 0x7f == 0 else { throw HermesLocalProcessError.unavailable }
        let code = (status >> 8) & 0xff
        guard Date.now < deadline, allocatedBytes(root) <= maxBytes, fileBytes(output) <= maxOutputBytes,
            fileBytes(stderr) <= maxOutputBytes
        else {
            throw HermesLocalProcessError.limit
        }
        var diagnostic: String?
        if capturesDiagnostic, let handle = try? FileHandle(forReadingFrom: stderr) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 8192) {
                let summary = HermesDiagnosticsService.safeSummary(String(decoding: data, as: UTF8.self))
                diagnostic = summary.isEmpty ? nil : summary
            }
        }
        return HermesLocalProcessOutput(data: try Data(contentsOf: output), code: code, diagnostic: diagnostic)
    }
    private static func fileBytes(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
    private static func allocatedBytes(_ root: URL) -> Int {
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        var total = 0
        for case let url as URL in files {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { total += fileBytes(url) }
        }
        return total
    }
}
