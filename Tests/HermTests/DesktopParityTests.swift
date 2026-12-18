import Foundation
import Testing
@testable import Herm

struct DesktopParityTests {
    @Test func turnExcludesOldEditsAndIncludesCommits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ args: String...) async throws -> Data {
            let result = try await HermesLocalProcess.captureInMemory(
                "/usr/bin/git", arguments: ["-C", root.path, "-c", "user.name=Test", "-c", "user.email=test@example.org"] + args,
                timeout: 5, environment: ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"])
            try #require(result.code == 0)
            return result.data
        }
        _ = try await git("init", "-q")
        _ = try await git("commit", "--allow-empty", "-qm", "start")
        let file = root.appendingPathComponent("a b")
        try Data("old\n".utf8).write(to: file)
        _ = try await git("add", ".")
        try Data("dirty\n".utf8).write(to: file)
        try Data("old".utf8).write(to: root.appendingPathComponent("existing"))
        let index = try await git("ls-files", "-s")
        _ = try await git("config", "filter.turn.clean", "touch unexpected-filter; cat")
        try Data("existing filter=turn\n".utf8).write(to: root.appendingPathComponent(".gitattributes"))
        let snapshot = try await TurnTree.capture(path: root.path)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("unexpected-filter").path))
        let after = try await git("ls-files", "-s")
        #expect(index == after)
        try Data("new\n".utf8).write(to: file)
        _ = try await git("commit", "-qam", "during")
        try Data("extra".utf8).write(to: root.appendingPathComponent(":new"))
        let changes = try await snapshot.changes()
        #expect(Set(changes.map(\.path)) == ["a b", ":new"])
        #expect(changes.contains { $0.text.contains("-dirty\n+new") })
        #expect(try await git("ls-files", "-s") != index)
    }

    @Test func journeyPreservesEdgesAndDates() {
        let nodes = HermesJourneyNode.parse(#"{"nodes":[{"id":"a","timestamp":123,"createdBy":"learn"},{"id":"b"}],"edges":[{"source":"b","target":"a"}]}"#)
        #expect(nodes.first?.neighbors == ["b"])
        #expect(nodes.last?.neighbors == ["a"])
        #expect(nodes.first?.date == Date(timeIntervalSince1970: 123))
    }

    @Test func displayIsBoundToItsAuthenticatedHost() throws {
        #expect(throws: (any Error).self) { try DisplayLink.url(URL(string: "http://example.org")!, ticket: "abc") }
        let url = try DisplayLink.url(URL(string: "https://example.org/path?token=secret")!, ticket: "a&b")
        #expect(url.absoluteString == "wss://example.org/path/api/display/ws?display_ticket=a%26b")
        #expect(!DisplayLink.owns(["holder": "human", "viewer_hash": "other"], viewer: "mine"))
    }

    @MainActor @Test func refusesDeviceRequestsByDefault() {
        let access = ComputerAccess()
        for method in ["device.authorize", "device.exec", "device.release", "device.cancel"] {
            var refused = false
            access.receive(method, id: "request", params: [:]) { refused = $0 == nil }
            #expect(refused)
            #expect(access.pending == nil)
        }
    }

    @Test func deviceRequiresExactOwnerAndGrant() {
        let scope = ComputerScope(profile: "p", session: "s")
        var params = ["profile":"p", "session_id":"s", "device_id":scope.deviceID, "grant":"once"]
        #expect(!scope.accepts(params, grant: nil))
        #expect(scope.accepts(params, grant: "once"))
        for key in ["profile", "session_id", "device_id", "grant"] {
            var different = params
            different[key] = "other"
            #expect(!scope.accepts(different, grant: "once"))
        }
        params.removeValue(forKey: "profile")
        #expect(!scope.accepts(params, grant: "once"))
    }
}
