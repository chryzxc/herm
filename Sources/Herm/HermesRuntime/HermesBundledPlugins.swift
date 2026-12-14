import Foundation

/// Installs the Hermes plugins bundled in `Resources/HermesPlugins` into a local Hermes through its own
/// `plugins.manage install`, and separately prepares the local simulator bridge.
/// Hermes installs only from Git, so each plugin is staged as a one-commit local repository first.
@MainActor
enum HermesBundledPlugins {
    static let names = ["herm", "herm-simulator"]
    private static var task: Task<Void, Never>?
    private static var simulatorTask: Task<Void, Never>?

    static func ensureSimulatorBridge() {
        guard simulatorTask == nil else { return }
        simulatorTask = Task {
            if !(await HermesSimulatorBridge.prepare()) { simulatorTask = nil }
        }
    }

    /// Once per launch; a failure retries on the next connection.
    static func ensure(client: HermesRPCClientProtocol) {
        guard task == nil else { return }
        task = Task {
            // The Command Line Tools provide git and python3; without them their shims prompt an install.
            guard await run("/usr/bin/xcode-select", ["-p"]) else {
                DebugLog.write("plugins: Command Line Tools unavailable; bundled plugins not installed")
                return
            }
            let installed = await install(client: client)
            if !installed { task = nil }
        }
    }

    static func manifestVersion(_ manifest: String) -> String {
        manifest.split(separator: "\n").lazy.compactMap { line -> String? in
            guard line.hasPrefix("version:") else { return nil }
            return line.dropFirst("version:".count).trimmingCharacters(in: .whitespaces)
        }.first ?? ""
    }

    /// Bundled is the source of truth: a missing or different version is replaced.
    static func needsInstall(bundled: String, installed: String?) -> Bool {
        !bundled.isEmpty && installed != bundled
    }

    static func install(
        client: HermesRPCClientProtocol,
        stageRepository: (URL, String) async throws -> URL = { try await stage($0, name: $1) }
    ) async -> Bool {
        guard let folder = Bundle.herm.url(forResource: "HermesPlugins", withExtension: nil) else { return false }
        let rpc = HermesWorkflowRPC(client: client, profileID: nil)
        do {
            let rows = try await rpc.plugins()
            for name in names {
                let source = folder.appendingPathComponent(name, isDirectory: true)
                let version = manifestVersion(
                    try String(contentsOf: source.appendingPathComponent("plugin.yaml"), encoding: .utf8))
                let row = rows.first { $0.name == name }
                guard needsInstall(bundled: version, installed: row?.version) else { continue }
                let repository = try await stageRepository(source, name)
                // Keep the user's on/off choice for a plugin they already have.
                try await rpc.installPlugin(identifier: repository.absoluteString, enable: row?.enabled ?? false)
                DebugLog.write("plugins: installed bundled \(name) \(version)")
            }
            return true
        } catch {
            DebugLog.write(
                "plugins: bundled install failed: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))")
            return false
        }
    }

    // The native authority does not expose plugins.manage. Only update copies
    // previously installed from Herm's own staging repository.
    private static var updating = Set<String>()

    static func refreshInstalledHerm(cli: HermesLocalGatewayAttach.CLI, home: String) {
        guard updating.insert(home).inserted else { return }
        Task {
            defer { updating.remove(home) }
            do {
                let installed = URL(fileURLWithPath: home).appendingPathComponent("plugins/herm")
                let manifest = installed.appendingPathComponent("plugin.yaml")
                guard FileManager.default.fileExists(atPath: manifest.path),
                    let folder = Bundle.herm.url(forResource: "HermesPlugins", withExtension: nil)
                else { return }
                let source = folder.appendingPathComponent("herm")
                let old = manifestVersion(try String(contentsOf: manifest, encoding: .utf8))
                let version = manifestVersion(
                    try String(contentsOf: source.appendingPathComponent("plugin.yaml"), encoding: .utf8))
                guard !old.isEmpty, version.compare(old, options: .numeric) == .orderedDescending,
                    await run("/usr/bin/xcode-select", ["-p"])
                else { return }
                let git = ["-C", installed.path]
                let origin = try await HermesLocalProcess.captureInMemory(
                    "/usr/bin/git",
                    arguments: git + ["remote", "get-url", "origin"], timeout: 6, environment: cli.environment)
                let expected = stagingURL("herm")
                guard origin.code == 0, owns(origin.data, expected: expected),
                    await run("/usr/bin/git", git + ["diff", "--quiet", "HEAD", "--"])
                else { return }
                let help = try await cli.capture(["plugins", "install", "--help"])
                let usage = String(decoding: help.data, as: UTF8.self)
                guard help.code == 0, ["--force", "--enable", "--no-enable"].allSatisfy({ usage.contains($0) })
                else { throw HermesLocalProcessError.unsupported }
                let list = try await cli.capture(["plugins", "list", "--user", "--json"])
                guard list.code == 0, let enabled = try installedChoice(list.data, version: old) else {
                    throw HermesLocalProcessError.unavailable
                }
                let repository = try await stage(source, name: "herm")
                let command = HermesCLICommand.bundledHermUpdate(repository, enabled: enabled)
                let result = try await HermesLocalProcess.captureInMemory(
                    cli.executable,
                    arguments: (cli.profile.map { ["-p", $0] } ?? []) + command.words, timeout: 120,
                    environment: cli.environment)
                guard result.code == 0, manifestVersion(try String(contentsOf: manifest, encoding: .utf8)) == version
                else { throw HermesLocalProcessError.unavailable }
            } catch {
                DebugLog.write(
                    "plugins: Herm bundle update failed: "
                        + HermesDiagnosticsService.safeSummary(error.localizedDescription))
            }
        }
    }

    static func owns(_ origin: Data, expected: URL) -> Bool {
        let raw = String(decoding: origin, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let base =
            expected.absoluteString.hasSuffix("/")
            ? String(expected.absoluteString.dropLast()) : expected.absoluteString
        return raw == base || raw == base + "/"
    }

    static func installedChoice(_ data: Data, version: String) throws -> Bool? {
        struct Entry: Decodable {
            let name, status, version: String
        }
        let matches = try JSONDecoder().decode([Entry].self, from: data).filter { $0.name == "herm" }
        guard matches.count == 1, let entry = matches.first, entry.version == version else { return nil }
        switch entry.status {
        case "enabled": return true
        case "disabled", "not enabled": return false
        default: return nil
        }
    }

    private static func stagingURL(_ name: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Herm/HermesPlugins/\(name)", isDirectory: true)
    }

    private static func stage(_ source: URL, name: String) async throws -> URL {
        let fm = FileManager.default
        let target = stagingURL(name)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for file in try fm.contentsOfDirectory(atPath: source.path)
        where !file.hasPrefix("test_") && !file.hasPrefix(".") && file != "__pycache__" {
            try fm.copyItem(at: source.appendingPathComponent(file), to: target.appendingPathComponent(file))
        }
        let git = ["-C", target.path, "-c", "user.name=Herm", "-c", "user.email=herm@localhost"]
        guard await run("/usr/bin/git", git + ["init", "-q"]),
            await run("/usr/bin/git", git + ["add", "-A"]),
            await run("/usr/bin/git", git + ["commit", "-q", "-m", name])
        else { throw CocoaError(.fileWriteUnknown) }
        return target
    }

    /// Runs without a shell; true on exit 0. Output is discarded.
    @discardableResult
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 60) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                return continuation.resume(returning: false)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }
}
