import Foundation
import Testing

@testable import Herm

struct HermesLocalProcessTests {
    @Test(arguments: [Int32(69), Int32(0)])
    func simulatorPollRequiresCompletedXcodeSetup(status: Int32) async {
        var commands: [[String]] = []
        let name = await HermesLocalSimulator.bootedName { executable, arguments in
            commands.append([executable] + arguments)
            if executable == "/usr/bin/xcodebuild" { return .init(data: Data(), code: status) }
            let json = #"{"devices":{"iOS":[{"name":"iPhone","state":"Booted"}]}}"#
            return .init(data: Data(json.utf8), code: 0)
        }
        let check = ["/usr/bin/xcodebuild", "-checkFirstLaunchStatus"]
        let list = ["/usr/bin/xcrun", "simctl", "list", "devices", "booted", "-j"]
        #expect(commands == (status == 0 ? [check, list] : [check]))
        #expect(name == (status == 0 ? "iPhone" : nil))
    }

    @Test func bootedSimulatorIsParsedFromSimctl() {
        let json = #"{"devices":{"iOS-18":[{"name":"iPhone 16","state":"Booted"}],"iOS-17":[]}}"#
        #expect(HermesLocalSimulator.parseBootedName(Data(json.utf8)) == "iPhone 16")
        #expect(HermesLocalSimulator.parseBootedName(Data(#"{"devices":{}}"#.utf8)) == nil)
    }

    @Test func captureTimesOut() async {
        await #expect(throws: HermesLocalProcessError.limit) {
            try await HermesLocalProcess.capture("/bin/sleep", arguments: ["5"], timeout: 0.1)
        }
    }

    @Test func capturePropagatesCancellation() async throws {
        let probe = Task {
            try await HermesLocalProcess.capture("/bin/sleep", arguments: ["5"], timeout: 2)
        }
        try await Task.sleep(for: .milliseconds(100))
        probe.cancel()
        await #expect(throws: CancellationError.self) { try await probe.value }
    }
}
