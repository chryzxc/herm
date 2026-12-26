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

    @Test func inMemoryDrainsBothStreamsAndWaitsForInheritedDescriptors() async throws {
        let empty = try await HermesLocalProcess.captureInMemory(
            "/bin/sh", arguments: ["-c", "exit 7"], timeout: 3, environment: [:])
        #expect(empty.code == 7 && empty.data.isEmpty)
        let script = """
            for i in 1 2 3 4; do
                /bin/dd if=/dev/zero bs=8192 count=8 2>/dev/null
                printf 'notice\\n' >&2
                /bin/dd if=/dev/zero bs=8192 count=4 >&2 2>/dev/null
            done
            (/bin/sleep 0.05; printf end) &
            """
        let output = try await HermesLocalProcess.captureInMemory(
            "/bin/sh", arguments: ["-c", script], timeout: 5, environment: [:],
            maxOutputBytes: 262147, capturesDiagnostic: true)
        #expect(output.data == Data(count: 262144) + Data("end".utf8))
        #expect(output.diagnostic?.hasPrefix("notice") == true)
    }

    @Test func inMemoryLimitsAndCancellationWakeIdleChildren() async throws {
        for script in ["printf long", "exec 1>&- 2>&-; /bin/sleep 5"] {
            await #expect(throws: HermesLocalProcessError.limit) {
                try await HermesLocalProcess.captureInMemory(
                    "/bin/sh", arguments: ["-c", script], timeout: 0.3, environment: [:], maxOutputBytes: 3)
            }
        }
        let task = Task {
            try await HermesLocalProcess.captureInMemory("/bin/sleep", arguments: ["5"], timeout: 3, environment: [:])
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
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
