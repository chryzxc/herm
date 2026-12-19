import Foundation

enum HermesLocalSimulator {
    static func bootedName(
        run: (String, [String]) async throws -> HermesLocalProcessOutput = {
            try await HermesLocalProcess.capture($0, arguments: $1, timeout: 5)
        }
    ) async -> String? {
        // Even listing devices can trigger Xcode's interactive first-launch installer.
        guard
            let setup = try? await run("/usr/bin/xcodebuild", ["-checkFirstLaunchStatus"]), setup.code == 0,
            let result = try? await run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"]),
            result.code == 0
        else { return nil }
        return parseBootedName(result.data)
    }

    static func parseBootedName(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let runtimes = root["devices"] as? [String: [[String: Any]]]
        else { return nil }
        return runtimes.values.flatMap(\.self).first { $0["state"] as? String == "Booted" }?["name"] as? String
    }
}
