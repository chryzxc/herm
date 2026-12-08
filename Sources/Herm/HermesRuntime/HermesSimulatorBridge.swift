import Darwin
import Foundation
import os

/// Framing is bounded before allocation; subprocess output is never treated as shell text.
struct HermesSimulatorPacketDecoder {
    static let maximumPayload = 32 * 1024 * 1024
    private var buffer = Data()

    mutating func append(_ data: Data) throws -> [(UInt8, Data)] {
        buffer.append(data)
        var packets: [(UInt8, Data)] = []
        while buffer.count >= 5 {
            let bytes = Array(buffer.prefix(5))
            let count = bytes.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
            guard [UInt8(73), UInt8(74)].contains(bytes[0]), count <= Self.maximumPayload else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard buffer.count >= count + 5 else { break }
            packets.append((bytes[0], Data(buffer.dropFirst(5).prefix(count))))
            buffer.removeFirst(count + 5)
        }
        return packets
    }
}

/// Keep the latest image between control packets. Control packets stay in wire order.
struct HermesSimulatorDisplayBuffer: Sendable {
    private var packets: [(UInt8, Data)] = []

    mutating func append(_ packet: (UInt8, Data)) {
        if packet.0 == 73, packets.last?.0 == 73 {
            packets[packets.count - 1] = packet
        } else {
            packets.append(packet)
        }
    }

    mutating func pop() -> (UInt8, Data)? {
        packets.isEmpty ? nil : packets.removeFirst()
    }
}

@MainActor
final class HermesSimulatorBridge {
    private var process: Process?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private let writes = DispatchQueue(label: "Herm.simulator.input")

    static var python: URL {
        if let path = ProcessInfo.processInfo.environment["HERM_SIMULATOR_PYTHON"] {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Herm/simulator-bridge/bin/python3")
    }

    /// What Scripts/setup-simulator-bridge.sh does: a private venv with gRPC, plus
    /// the bundled scripts the `herm-simulator` plugin runs. Only Macs with simulators or emulators get it.
    static func prepare() async -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        if ProcessInfo.processInfo.environment["HERM_SIMULATOR_PYTHON"] != nil { return true }
        guard
            ["Library/Developer/CoreSimulator/Devices", "Library/Android/sdk"].contains(where: {
                fm.fileExists(atPath: home.appendingPathComponent($0).path)
            }),
            let bundled = Bundle.herm.url(forResource: "SimulatorBridge", withExtension: nil)
        else { return false }
        let root = python.deletingLastPathComponent().deletingLastPathComponent()
        guard
            await HermesSimulatorSetup.prepare(
                python: python, root: root, lock: bundled.appendingPathComponent("requirements.lock"),
                executable: fm.isExecutableFile(atPath: python.path), run: HermesBundledPlugins.run
            )
        else { return false }
        let resources = root.appendingPathComponent("resources", isDirectory: true)
        do {
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            for file in try fm.contentsOfDirectory(atPath: bundled.path) where file.hasSuffix(".py") {
                let target = resources.appendingPathComponent(file)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.copyItem(at: bundled.appendingPathComponent(file), to: target)
            }
            return true
        } catch {
            return false
        }
    }

    func start(
        platform: String, device: String, boot: Bool = false, displayVisible: Bool = true,
        receive: @escaping @MainActor @Sendable (UInt8, Data) async -> Void,
        ended: @escaping @MainActor @Sendable () -> Void
    ) throws {
        stop()
        guard FileManager.default.isExecutableFile(atPath: Self.python.path),
            let folder = Bundle.herm.url(forResource: "SimulatorBridge", withExtension: nil)
        else {
            throw NSError(
                domain: "HermSimulator", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Herm is still setting up simulator controls. Wait a minute, then retry."
                ])
        }
        let child = Process()
        child.executableURL = Self.python
        let mode = boot ? ["boot"] : displayVisible ? [] : ["paused"]
        child.arguments = [folder.appendingPathComponent("bridge.py").path, platform, device] + mode
        child.environment = ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { _, new in
            new
        }
        let output = Pipe()
        let inputPipe = try Self.protectedInputPipe()
        child.standardOutput = output
        child.standardInput = inputPipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        input = inputPipe.fileHandleForWriting
        let handle = output.fileHandleForReading
        let pending = OSAllocatedUnfairLock(initialState: HermesSimulatorDisplayBuffer())
        let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        delivery = Task.detached {
            for await _ in signals {
                while !Task.isCancelled, let (kind, payload) = pending.withLock({ $0.pop() }) {
                    await receive(kind, payload)
                }
            }
            if !Task.isCancelled { await ended() }
        }
        reader = Task.detached {
            defer {
                try? handle.close()
                signal.finish()
            }
            var decoder = HermesSimulatorPacketDecoder()
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            do {
                while !Task.isCancelled {
                    // A static Android display may emit only one frame; never wait to fill a read buffer.
                    let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    let packets = try decoder.append(Data(bytes.prefix(count)))
                    guard !packets.isEmpty, !Task.isCancelled else { continue }
                    pending.withLock { buffer in
                        for packet in packets { buffer.append(packet) }
                    }
                    signal.yield(())
                }
            } catch {}
        }
    }

    /// Shuts down only devices Herm booted (the bridge's owned-devices ledger); a device the user
    /// started elsewhere is never in it. The helper outlives Herm, so quit does not wait for it.
    static func shutdownOwned(_ platform: String = "all") {
        guard FileManager.default.isExecutableFile(atPath: python.path),
            let folder = Bundle.herm.url(forResource: "SimulatorBridge", withExtension: nil)
        else { return }
        let child = Process()
        child.executableURL = python
        child.arguments = [folder.appendingPathComponent("bridge.py").path, platform, "", "shutdown"]
        child.environment = ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { _, new in
            new
        }
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { DebugLog.write("simulator: owned-device shutdown did not start") }
    }

    /// Discovery helpers can exit before a queued release-input write reaches the pipe.
    static func protectedInputPipe() throws -> Pipe {
        let pipe = Pipe()
        guard fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return pipe
    }

    func send(_ event: [String: Any]) {
        guard let input, let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        writes.async { try? input.write(contentsOf: data + Data([10])) }
    }

    func stop() {
        reader?.cancel()
        reader = nil
        delivery?.cancel()
        delivery = nil
        if let input {
            writes.async { try? input.close() }
        }
        input = nil
        if let process, process.isRunning {
            // EOF releases held input and shuts down only the bridge-owned iOS companion.
            Task.detached {
                try? await Task.sleep(for: .seconds(4))
                if process.isRunning { process.terminate() }
            }
        }
        process = nil
    }
}
