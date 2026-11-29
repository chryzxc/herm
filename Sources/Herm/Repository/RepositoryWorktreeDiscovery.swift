import Foundation

/// Shares only overlapping common-directory probes for the same checkout.
enum RepositoryWorktreeDiscovery {
    typealias Runner = @Sendable (String, [String]) async -> (output: String, exitCode: Int32)
    private static let reads = RepositoryReadFlights<String, String?>()

    static func commonDirectory(path: String, fresh: Bool, runner: @escaping Runner) async -> String? {
        let checkout = URL(fileURLWithPath: path).standardizedFileURL.path
        return await reads.read(key: checkout, fresh: fresh) {
            let result = await runner(path, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
            guard result.exitCode == 0, result.output.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: result.output).standardizedFileURL.resolvingSymlinksInPath().path
        }
    }
}
