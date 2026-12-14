import Foundation
import Testing

@testable import Herm

@MainActor
private final class BundledPluginClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var rows: [[String: Any]] = []
    var installs: [[String: Any]] = []
    var failList = false
    var failInstall = false

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if params["action"] as? String == "list" {
            if failList { throw CocoaError(.fileReadUnknown) }
            return ["plugins": rows]
        }
        installs.append(params)
        return ["ok": !failInstall]
    }
}

@MainActor
struct HermesBundledPluginsTests {
    private func stage(_ source: URL, _ name: String) async throws -> URL {
        URL(fileURLWithPath: "/fixture/\(name)")
    }

    private func checkout(_ root: URL) async throws -> (origin: URL, installed: URL) {
        let origin = root.appendingPathComponent("Herm Data/herm", isDirectory: true)
        let installed = root.appendingPathComponent("installed", isDirectory: true)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try Data("name: herm\nversion: 1.1.0\n".utf8).write(to: origin.appendingPathComponent("plugin.yaml"))
        try Data("original".utf8).write(to: origin.appendingPathComponent("__init__.py"))
        let git = [
            "-C", origin.path, "-c", "user.name=Herm", "-c", "user.email=herm@localhost", "-c", "commit.gpgSign=false",
        ]
        for args in [
            ["init", "-q"], ["add", "-A"], ["commit", "-qm", "fixture"],
            ["clone", "-q", origin.absoluteString, installed.path],
        ] {
            try #require(await HermesBundledPlugins.run("/usr/bin/git", git + args))
        }
        return (origin, installed)
    }

    @Test func sameVersionRefreshOnlyReplacesCleanManagedCopies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (origin, installed) = try await checkout(root)
        func needsUpdate(_ expected: URL) async throws -> Bool {
            try await HermesBundledPlugins.needsManagedUpdate(
                source: origin, installed: installed, version: "1.1.0", expectedOrigin: expected)
        }
        #expect(try await !needsUpdate(origin))
        try Data("changed".utf8).write(to: origin.appendingPathComponent("__init__.py"))
        let cache = installed.appendingPathComponent("__pycache__")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data().write(to: cache.appendingPathComponent("module.pyc"))
        #expect(try await needsUpdate(origin))
        #expect(try await !needsUpdate(root))
        let extra = installed.appendingPathComponent("notes.txt")
        try Data().write(to: extra)
        #expect(try await !needsUpdate(origin))
        try FileManager.default.removeItem(at: extra)
        try Data("version: 1.0.0".utf8).write(to: origin.appendingPathComponent("plugin.yaml"))
        #expect(try await !needsUpdate(origin))
        try Data("version: 1.2.0".utf8).write(to: origin.appendingPathComponent("plugin.yaml"))
        #expect(try await needsUpdate(origin))
        try Data("edited".utf8).write(to: installed.appendingPathComponent("__init__.py"))
        #expect(try await !needsUpdate(origin))
    }

    @Test func installPreservesChoicesAndSkipsMatchingVersions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (origin, installed) = try await checkout(root)
        let client = BundledPluginClient()
        #expect(await HermesBundledPlugins.install(client: client, stageRepository: stage))
        #expect(client.installs.count == 2)
        #expect(client.installs.allSatisfy { $0["enable"] as? Bool == false })
        #expect(client.installs.allSatisfy { $0["force"] as? Bool == true })

        client.installs = []
        client.rows = [
            ["name": "herm", "key": "herm", "status": "enabled", "version": "1.1.0", "install_dir": installed.path],
            ["name": "herm-simulator", "key": "herm-simulator", "status": "disabled", "version": "old"],
        ]
        #expect(await HermesBundledPlugins.install(client: client, expectedOrigin: origin, stageRepository: stage))
        #expect(client.installs.compactMap { $0["enable"] as? Bool } == [true, false])

        let folder = try #require(Bundle.module.url(forResource: "HermesPlugins", withExtension: nil))
        for index in client.rows.indices {
            let name = try #require(client.rows[index]["name"] as? String)
            let text = try String(contentsOf: folder.appendingPathComponent("\(name)/plugin.yaml"), encoding: .utf8)
            client.rows[index]["install_dir"] = folder.appendingPathComponent(name).path
            client.rows[index]["version"] = HermesBundledPlugins.manifestVersion(text)
        }
        client.installs = []
        #expect(await HermesBundledPlugins.install(client: client, stageRepository: stage))
        #expect(client.installs.isEmpty)
    }

    @Test func failuresReturnFalseAndRetriesNeverEnableMissingPlugins() async {
        let client = BundledPluginClient()
        client.failList = true
        #expect(!(await HermesBundledPlugins.install(client: client, stageRepository: stage)))
        #expect(client.installs.isEmpty)
        client.failList = false
        #expect(!(await HermesBundledPlugins.install(client: client) { _, _ in throw CocoaError(.fileWriteUnknown) }))
        #expect(client.installs.isEmpty)
        client.failInstall = true
        #expect(!(await HermesBundledPlugins.install(client: client, stageRepository: stage)))
        client.failInstall = false
        #expect(await HermesBundledPlugins.install(client: client, stageRepository: stage))
        #expect(client.installs.count == 3)
        #expect(client.installs.allSatisfy { $0["enable"] as? Bool == false })
    }

    @Test func nativeBundleUpgradeRequiresKnownSourceAndPreservesChoice() throws {
        let repository = URL(fileURLWithPath: "/fixture/Herm Data/herm", isDirectory: false)
        #expect(HermesBundledPlugins.owns(Data((repository.absoluteString + "/\n").utf8), expected: repository))
        #expect(!HermesBundledPlugins.owns(Data("file:///different/herm".utf8), expected: repository))
        let inventory = Data(#"[{"name":"herm","version":"1.2.0","status":"disabled"}]"#.utf8)
        #expect(try HermesBundledPlugins.installedChoice(inventory, version: "1.2.0") == false)
        #expect(try HermesBundledPlugins.installedChoice(inventory, version: "1.1.0") == nil)
        let enabled = Data(#"[{"name":"herm","version":"1.1.0","status":"enabled"}]"#.utf8)
        #expect(try HermesBundledPlugins.installedChoice(enabled, version: "1.1.0") == true)
        let command = HermesCLICommand.bundledHermUpdate(repository, enabled: true)
        #expect(try command.rendered() == "'plugins' 'install' 'file:///fixture/Herm%20Data/herm' '--force' '--enable'")
        #expect(HermesCLICommand.bundledHermUpdate(repository, enabled: false).words.last == "--no-enable")
    }

    @Test func installsMissingOrDifferentVersionsOnly() {
        #expect(HermesBundledPlugins.needsInstall(bundled: "1.2.0", installed: nil))
        #expect(HermesBundledPlugins.needsInstall(bundled: "1.2.0", installed: "1.1.0"))
        #expect(!HermesBundledPlugins.needsInstall(bundled: "1.2.0", installed: "1.2.0"))
        #expect(!HermesBundledPlugins.needsInstall(bundled: "", installed: nil))
    }

    @Test func everyBundledPluginShipsAVersionedManifest() throws {
        let folder = try #require(Bundle.module.url(forResource: "HermesPlugins", withExtension: nil))
        for name in HermesBundledPlugins.names {
            let manifest = try String(
                contentsOf: folder.appendingPathComponent("\(name)/plugin.yaml"), encoding: .utf8)
            #expect(manifest.contains("name: \(name)\n"))
            #expect(!HermesBundledPlugins.manifestVersion(manifest).isEmpty)
        }
        #expect(HermesBundledPlugins.manifestVersion("name: x\nversion: 1.2.0\n") == "1.2.0")
    }
}
