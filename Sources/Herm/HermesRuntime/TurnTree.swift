import Foundation

/// Keep both the temporary index and any uncommitted blobs outside the repository.
final class TurnTree: Equatable, Sendable {
    private let path: String
    private let directory: URL
    private let objects: String
    private let start: String
    private enum Failure: Error { case unavailable }

    static func == (lhs: TurnTree, rhs: TurnTree) -> Bool { lhs === rhs }

    private init(path: String, directory: URL, objects: String, start: String) {
        self.path = path
        self.directory = directory
        self.objects = objects
        self.start = start
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func capture(path: String) async throws -> TurnTree {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let objects = try await git(path, [:], ["rev-parse", "--path-format=absolute", "--git-path", "objects"])
            guard objects.hasSuffix("\n"), !objects.contains(":") else { throw Failure.unavailable }
            let location = String(objects.dropLast())
            let start = try await snapshot(path, directory, location)
            return TurnTree(path: path, directory: directory, objects: location, start: start)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func environment(_ directory: URL, _ objects: String) -> [String: String] {
        ["GIT_OBJECT_DIRECTORY": directory.path, "GIT_ALTERNATE_OBJECT_DIRECTORIES": objects,
         "GIT_INDEX_FILE": directory.appendingPathComponent(UUID().uuidString).path]
    }

    private static func snapshot(_ path: String, _ directory: URL, _ objects: String) async throws -> String {
        let env = environment(directory, objects)
        let index = try await git(path, [:], ["rev-parse", "--path-format=absolute", "--git-path", "index"])
        guard index.hasSuffix("\n"), let target = env["GIT_INDEX_FILE"] else { throw Failure.unavailable }
        try FileManager.default.copyItem(atPath: String(index.dropLast()), toPath: target)
        defer { try? FileManager.default.removeItem(atPath: target) }
        let unresolved = try await git(path, env, ["ls-files", "-u"])
        guard unresolved.isEmpty else { throw Failure.unavailable }
        // A passive comparison must not run a repository's external clean filters.
        let keys = try await git(path, env, ["config", "--null", "--name-only", "--list"])
        var options = ["-c", "core.splitIndex=false"]
        for key in keys.split(separator: "\0") where key.hasPrefix("filter.") {
            guard !key.contains("="), !key.contains("\n") else { throw Failure.unavailable }
            if key.hasSuffix(".clean") || key.hasSuffix(".process") || key.hasSuffix(".required") {
                options += ["-c", String(key) + (key.hasSuffix(".required") ? "=false" : "=")]
            }
        }
        try await git(path, env, options + ["add", "-A", "--", ":/"])
        let tree = try await git(path, env, options + ["write-tree"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(tree.count), tree.allSatisfy(\.isHexDigit) else { throw Failure.unavailable }
        return tree
    }

    func changes() async throws -> [RepositoryDiff] {
        let end = try await Self.snapshot(path, directory, objects)
        let env = Self.environment(directory, objects)
        let diff = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames"]
        let names = try await Self.git(path, env, diff + ["--name-only", "-z", start, end, "--"])
        let paths = names.split(separator: "\0").map(String.init)
        guard paths.count <= 100 else { throw Failure.unavailable }
        var remaining = 512 * 1024
        var result: [RepositoryDiff] = []
        for file in paths {
            let text = try await Self.git(path, env, diff + [start, end, "--", ":(literal)" + file])
            remaining -= text.utf8.count
            guard remaining >= 0 else { throw Failure.unavailable }
            result.append(RepositoryDiff(path: file, text: text, isTruncated: false, isStaged: false))
        }
        return result
    }

    @discardableResult
    private static func git(_ path: String, _ overrides: [String: String], _ words: [String]) async throws -> String {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env.merge(overrides) { _, new in new }
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_ALLOW_PROTOCOL"] = ""
        env["GIT_NO_LAZY_FETCH"] = "1"
        let result = try await HermesLocalProcess.captureInMemory(
            "/usr/bin/git", arguments: ["-C", path, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + words,
            timeout: 5, environment: env, maxOutputBytes: 512 * 1024)
        guard result.code == 0, let text = String(data: result.data, encoding: .utf8) else { throw Failure.unavailable }
        return text
    }
}
