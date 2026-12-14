import Foundation

/// Keeps local integrations in sync through the native CLI or legacy plugin RPC.
/// The simulator bridge is prepared separately.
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
                task = nil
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

    /// New installs and the separate simulator integration use the manifest version.
    static func needsInstall(bundled: String, installed: String?) -> Bool {
        !bundled.isEmpty && installed != bundled
    }

    static func install(
        client: HermesRPCClientProtocol,
        expectedOrigin: URL = stagingURL("herm"),
        stageRepository: (URL, String) async throws -> URL = { try await stagedRepository($0, name: $1) }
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
                if name == "herm", let row {
                    guard rows.filter({ $0.name == name }).count == 1,
                        ["enabled", "disabled", "not enabled"].contains(row.status),
                        row.pinnedRevision.isEmpty
                    else { continue }
                    let installed =
                        row.installDirectory.flatMap { path in
                            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
                        } ?? HermesDesktopPluginCatalog.defaultHome().appendingPathComponent("plugins/herm")
                    guard
                        try await needsManagedUpdate(
                            source: source, installed: installed,
                            version: row.version, expectedOrigin: expectedOrigin)
                    else { continue }
                } else if !needsInstall(bundled: version, installed: row?.version) {
                    continue
                }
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

    // A native gateway lacks plugins.manage. Keep one in-flight check per profile.
    private static var updating = Set<String>()

    static func refreshInstalledHerm(cli: HermesLocalGatewayAttach.CLI, home: String) {
        guard updating.insert(home).inserted else { return }
        Task {
            defer { updating.remove(home) }
            for attempt in 0...1 {
                do {
                    try await updateInstalledHerm(cli: cli, home: home)
                    return
                } catch {
                    DebugLog.write(
                        "plugins: Herm bundle update failed: "
                            + HermesDiagnosticsService.safeSummary(error.localizedDescription))
                    guard attempt == 0, !Task.isCancelled else { return }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private static func updateInstalledHerm(cli: HermesLocalGatewayAttach.CLI, home: String) async throws {
        let installed = URL(fileURLWithPath: home).appendingPathComponent("plugins/herm")
        let manifest = installed.appendingPathComponent("plugin.yaml")
        guard FileManager.default.fileExists(atPath: manifest.path),
            let folder = Bundle.herm.url(forResource: "HermesPlugins", withExtension: nil)
        else { return }
        let source = folder.appendingPathComponent("herm")
        let old = manifestVersion(try String(contentsOf: manifest, encoding: .utf8))
        guard
            try await needsManagedUpdate(
                source: source, installed: installed, version: old, expectedOrigin: stagingURL("herm"))
        else { return }
        func invoke(_ words: [String], timeout: TimeInterval = 30) async throws -> Data {
            let result = try await HermesLocalProcess.captureInMemory(
                cli.executable, arguments: (cli.profile.map { ["-p", $0] } ?? []) + words,
                timeout: timeout, environment: cli.environment)
            guard result.code == 0 else { throw HermesLocalProcessError.unavailable }
            return result.data
        }
        let usage = String(decoding: try await invoke(["plugins", "install", "--help"]), as: UTF8.self)
        guard ["--force", "--enable", "--no-enable"].allSatisfy({ usage.contains($0) })
        else { throw HermesLocalProcessError.unsupported }
        let repository = try await stagedRepository(source, name: "herm")
        let list = try await invoke(["plugins", "list", "--user", "--json"])
        guard let enabled = try installedChoice(list, version: old), try await cli.expectedAuthority().matches(home)
        else { throw HermesLocalProcessError.unavailable }
        let command = HermesCLICommand.bundledHermUpdate(repository, enabled: enabled)
        _ = try await invoke(command.words, timeout: 300)
        guard try matchesBundle(source: source, installed: installed) else { throw HermesLocalProcessError.unavailable }
        DebugLog.write("plugins: updated Herm integration")
    }

    private static func shippedFiles(_ source: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: source.path).filter {
            !$0.hasPrefix("test_") && !$0.hasPrefix(".") && $0 != "__pycache__"
        }
    }

    static func matchesBundle(source: URL, installed: URL) throws -> Bool {
        let files = try shippedFiles(source)
        return Set(files) == Set(try shippedFiles(installed))
            && files.allSatisfy {
                FileManager.default.contentsEqual(
                    atPath: source.appendingPathComponent($0).path,
                    andPath: installed.appendingPathComponent($0).path)
            }
    }

    static func needsManagedUpdate(source: URL, installed: URL, version: String, expectedOrigin: URL) async throws
        -> Bool
    {
        let fm = FileManager.default
        let manifest = "plugin.yaml"
        let shipped = manifestVersion(try String(contentsOf: source.appendingPathComponent(manifest), encoding: .utf8))
        let gitDirectory = installed.appendingPathComponent(".git")
        guard !version.isEmpty, !shipped.isEmpty, shipped.compare(version, options: .numeric) != .orderedAscending,
            fm.fileExists(atPath: gitDirectory.path),
            try installed.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
            try gitDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
            try manifestVersion(String(contentsOf: installed.appendingPathComponent(manifest), encoding: .utf8))
                == version,
            try !matchesBundle(source: source, installed: installed),
            await run("/usr/bin/xcode-select", ["-p"])
        else { return false }
        let git = ["-C", installed.path]
        let origin = try await HermesLocalProcess.captureInMemory(
            "/usr/bin/git",
            arguments: git + ["remote", "get-url", "origin"], timeout: 6,
            environment: HermesEnvironment.processEnvironment())
        guard origin.code == 0, owns(origin.data, expected: expectedOrigin) else { return false }
        // Skip local commits, edits, and unknown files. Python bytecode is regenerated by Hermes.
        let status = try await HermesLocalProcess.captureInMemory(
            "/usr/bin/git",
            arguments: git + ["status", "--porcelain", "--untracked-files=all"], timeout: 6,
            environment: HermesEnvironment.processEnvironment())
        guard status.code == 0,
            String(decoding: status.data, as: UTF8.self).split(separator: "\n").allSatisfy({
                $0.hasPrefix("?? __pycache__/") && $0.hasSuffix(".pyc")
            })
        else { return false }
        return await run("/usr/bin/git", git + ["diff", "--quiet", "origin/HEAD", "HEAD", "--"])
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

    // All profiles install from the same URL. Concurrent connections must not
    // rebuild a repository while another profile is cloning it.
    private static var staged: [String: Task<URL, Error>] = [:]

    private static func stagedRepository(_ source: URL, name: String) async throws -> URL {
        if let existing = staged[name] { return try await existing.value }
        let work = Task { try await stage(source, name: name) }
        staged[name] = work
        do { return try await work.value } catch {
            staged[name] = nil
            throw error
        }
    }

    private static func stage(_ source: URL, name: String) async throws -> URL {
        let fm = FileManager.default
        let target = stagingURL(name)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for file in try shippedFiles(source) {
            try fm.copyItem(at: source.appendingPathComponent(file), to: target.appendingPathComponent(file))
        }
        let git = [
            "-C", target.path, "-c", "user.name=Herm", "-c", "user.email=herm@localhost", "-c", "commit.gpgSign=false",
        ]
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
