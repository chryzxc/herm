import AppKit
import CoreGraphics
import Darwin
import Foundation
import Testing

@testable import Herm

struct SessionSimulatorTests {
    @Test func busySimulatorDisplayKeepsOnlyTheLatestFrameBetweenControlPackets() {
        var buffer = HermesSimulatorDisplayBuffer()
        buffer.append((74, Data([1])))
        for index in 0...119 { buffer.append((73, Data([UInt8(index)]))) }
        buffer.append((74, Data([2])))
        for index in 120...239 { buffer.append((73, Data([UInt8(index)]))) }
        buffer.append((74, Data([3])))

        for (kind, byte): (UInt8, UInt8) in [(74, 1), (73, 119), (74, 2), (73, 239), (74, 3)] {
            let packet = buffer.pop()
            #expect(packet?.0 == kind)
            #expect(packet?.1 == Data([byte]))
        }
        #expect(buffer.pop() == nil)

        // A static Android display may send a single image and then go quiet.
        buffer.append((73, Data([42])))
        #expect(buffer.pop()?.1 == Data([42]))
    }

    @Test func letterboxingAndDragCoordinatesStayInsideDevice() throws {
        let rect = SessionSimulatorGeometry.fittedRect(
            source: CGSize(width: 400, height: 800), bounds: CGRect(x: 0, y: 0, width: 600, height: 600))
        #expect(rect == CGRect(x: 150, y: 0, width: 300, height: 600))
        #expect(SessionSimulatorGeometry.normalizedPoint(CGPoint(x: 20, y: 300), imageRect: rect) == nil)
        #expect(
            SessionSimulatorGeometry.normalizedPoint(CGPoint(x: 300, y: 300), imageRect: rect)
                == CGPoint(x: 0.5, y: 0.5))
        #expect(SessionSimulatorGeometry.normalizedPoint(CGPoint(x: 150, y: 0), imageRect: rect) == .zero)
        #expect(
            SessionSimulatorGeometry.normalizedPoint(CGPoint(x: 900, y: -20), imageRect: rect, clamp: true)
                == CGPoint(x: 1, y: 0))
        #expect(SessionSimulatorGeometry.normalizedPoint(.zero, imageRect: .zero) == nil)
        #expect(SessionSimulatorGeometry.fittedRect(source: .zero, bounds: rect) == .zero)
    }

    @Test func stageReservesRailAndPreservesScreenAspect() {
        let source = CGSize(width: 390, height: 844)
        for available in [
            CGSize(width: 320, height: 720), CGSize(width: 600, height: 720), CGSize(width: 600, height: 200),
        ] {
            let canvas = SessionSimulatorGeometry.stageCanvasSize(source: source, available: available)
            #expect(canvas.width + 62 <= available.width + 0.001)
            #expect(canvas.height + 16 <= available.height + 0.001)
            #expect(abs((canvas.width - 20) / (canvas.height - 20) - source.width / source.height) < 0.001)
        }
    }

    @Test func deviceShellPreservesAspectRatioAndScreenCoordinates() {
        for platform in SessionSimulatorPlatform.allCases {
            for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
                let rect = SessionSimulatorGeometry.fittedRect(
                    source: size, bounds: CGRect(x: 10, y: 10, width: 280, height: 500))
                #expect(abs(rect.width / rect.height - size.width / size.height) < 0.001)
                #expect(
                    SessionSimulatorGeometry.screenRadius(rect: rect, platform: platform) < min(rect.width, rect.height)
                        / 2)
                #expect(
                    SessionSimulatorGeometry.normalizedPoint(
                        CGPoint(x: rect.midX, y: rect.midY), imageRect: rect) == CGPoint(x: 0.5, y: 0.5))
            }
        }
    }

    @Test @MainActor func liveSimulatorPixelsDoNotCoverTheShellCorners() throws {
        func bitmap(width: Int, height: Int) throws -> CGContext {
            try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        let source = try bitmap(width: 200, height: 400)
        source.setFillColor(CGColor(gray: 1, alpha: 1))
        source.fill(CGRect(x: 0, y: 0, width: 200, height: 400))
        let frame = try #require(source.makeImage())

        for platform in SessionSimulatorPlatform.allCases {
            let canvas = SessionSimulatorCanvas.SimulatorCanvas(frame: CGRect(x: 0, y: 0, width: 220, height: 420))
            canvas.platform = platform
            canvas.show(frame, frozen: false)
            canvas.layoutSubtreeIfNeeded()
            let screen = try bitmap(width: 220, height: 420)
            let layer = try #require(canvas.layer)
            layer.render(in: screen)
            let rendered = NSBitmapImageRep(cgImage: try #require(screen.makeImage()))
            let center = try #require(rendered.colorAt(x: 110, y: 210)?.usingColorSpace(.deviceRGB))
            #expect(center.redComponent > 0.95 && center.alphaComponent > 0.95)
            for (x, y) in [(11, 11), (208, 11), (11, 408), (208, 408)] {
                let corner = try #require(rendered.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                #expect(corner.alphaComponent < 0.1 || corner.redComponent < 0.1)
            }
        }
    }

    @Test @MainActor func simulatorTabsRestoreOnlyInTheirSessionAndLegacyLayoutsDecode() throws {
        let legacy = Data(#"{"selected":"Timeline","closed":"Browser","recentClosed":[]}"#.utf8)
        #expect(try JSONDecoder().decode(InspectorPresentation.self, from: legacy).simulatorSections == nil)
        let suite = "HermSimulatorTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspacePresentationStore(defaults: defaults)
        store.save(
            InspectorPresentation(selected: "iOS Simulator", simulatorSections: ["iOS Simulator"]),
            identity: "session-a")
        #expect(store.load("session-a")?.simulatorSections == ["iOS Simulator"])
        #expect(store.load("session-b") == nil)
        #expect(SessionInspector.Section.iosSimulator.navigationTitle == "iOS Simulator")
        #expect(SessionInspector.Section.androidEmulator.navigationTitle == "Android Emulator")
    }

    @Test @MainActor func stoppingAnUnusedCaptureIsIdempotent() {
        let capture = SessionSimulatorCapture()
        capture.stop()
        capture.stop()
        #expect(capture.image == nil)
        #expect(!capture.isLoading)
        #expect(capture.devices.isEmpty)
    }
    @Test func launchReceiptsRejectErrorsForeignHostsAndUnrelatedTools() throws {
        let json =
            #"{"schema":"herm.simulator.v1","status":"ready","platform":"ios","device_id":"uuid","device_name":"Phone","host":"local"}"#
        let receipt = try #require(
            SessionSimulatorLaunch.receipt(tool: "herm_simulator", result: json, isError: false, localHost: "local"))
        #expect(receipt.target == .ios)
        #expect(
            SessionSimulatorLaunch.receipt(tool: "terminal", result: json, isError: false, localHost: "local") == nil)
        #expect(
            SessionSimulatorLaunch.receipt(tool: "herm_simulator", result: json, isError: true, localHost: "local")
                == nil)
        #expect(
            SessionSimulatorLaunch.receipt(tool: "herm_simulator", result: json, isError: false, localHost: "remote")
                == nil)
        #expect(
            SessionSimulatorLaunch.receipt(
                tool: "herm_simulator", result: "not JSON", isError: false, localHost: "local") == nil)
        #expect(
            SessionSimulatorLaunch.receipt(
                tool: "herm_simulator", result: json.replacingOccurrences(of: "ready", with: "selection_required"),
                isError: false, localHost: "local") == nil)
    }

    @Test @MainActor func launchRequestsAreSessionScopedAndDeduplicated() throws {
        let json =
            #"{"schema":"herm.simulator.v1","status":"ready","platform":"android","device_id":"emulator-5554","device_name":"Pixel_9","host":"local"}"#
        let receipt = try #require(
            SessionSimulatorLaunch.receipt(tool: "herm_simulator", result: json, isError: false, localHost: "local"))
        let store = SessionSimulatorLaunchStore()
        store.present(receipt, session: "a", callID: "call")
        #expect(store.request(for: "a", platform: .android)?.callID == "call")
        #expect(store.request(for: "b", platform: .android) == nil)
        #expect(store.request(for: "a", platform: .ios) == nil)
        store.present(receipt, session: "a", callID: "call")
        #expect(store.latest?.callID == "call")
    }

    @Test @MainActor func exitedBridgeTurnsBrokenPipeIntoAnErrorInsteadOfTerminatingHerm() throws {
        let pipe = try HermesSimulatorBridge.protectedInputPipe()
        defer { try? pipe.fileHandleForWriting.close() }
        #expect(fcntl(pipe.fileHandleForWriting.fileDescriptor, F_GETNOSIGPIPE) == 1)
        try pipe.fileHandleForReading.close()
        #expect(throws: (any Error).self) {
            try pipe.fileHandleForWriting.write(contentsOf: Data("release\n".utf8))
        }
    }

    @Test @MainActor func connectionBannerRequiresMatchingSessionLaunchAndLiveDisplay() {
        let store = SessionSimulatorLaunchStore()
        let receipt = SessionSimulatorLaunch(
            schema: "herm.simulator.v1", status: "ready", platform: "android",
            deviceID: "emulator-5554", deviceName: "Pixel", host: "local")
        store.present(receipt, session: "a", callID: "launch")
        #expect(store.connectedLaunches(for: "a").isEmpty)
        let owner = UUID()
        store.setConnected(true, owner: owner, session: "b", platform: .android, deviceID: receipt.deviceID)
        #expect(store.connectedLaunches(for: "a").isEmpty)
        #expect(store.connectedLaunches(for: "b").isEmpty)
        store.setConnected(true, owner: owner, session: "a", platform: .android, deviceID: "emulator-5556")
        #expect(store.connectedLaunches(for: "a").isEmpty)
        store.setConnected(true, owner: owner, session: "a", platform: .android, deviceID: receipt.deviceID)
        #expect(store.connectedLaunches(for: "a").count == 1)
        store.setConnected(false, owner: UUID(), session: "a", platform: .android, deviceID: receipt.deviceID)
        #expect(store.connectedLaunches(for: "a").count == 1)
        store.setConnected(false, owner: owner, session: "a", platform: .android, deviceID: receipt.deviceID)
        #expect(store.connectedLaunches(for: "a").isEmpty)
    }

    @Test func directBridgeRejectsOversizedAndUnknownPackets() throws {
        var decoder = HermesSimulatorPacketDecoder()
        #expect(throws: (any Error).self) { try decoder.append(Data([73, 127, 255, 255, 255])) }
        var unknown = HermesSimulatorPacketDecoder()
        #expect(throws: (any Error).self) { try unknown.append(Data([0, 0, 0, 0, 0])) }
        var partial = HermesSimulatorPacketDecoder()
        #expect(try partial.append(Data([74, 0, 0])).isEmpty)
        let packets = try partial.append(Data([0, 2, 123, 125, 73, 0, 0, 0, 1, 42]))
        #expect(packets.count == 2)
        #expect(packets[0].1 == Data("{}".utf8))
        #expect(packets[1].1 == Data([42]))
    }

    @Test @MainActor func directInventoryNeverGuessesBetweenDevicesAndReportsDisconnect() {
        let capture = SessionSimulatorCapture()
        capture.receive(
            kind: 74, data: Data(#"{"devices":[{"id":"a","name":"Phone"},{"id":"b","name":"Tablet"}]}"#.utf8))
        #expect(capture.selectedID.isEmpty)
        capture.receive(kind: 74, data: Data(#"{"devices":[{"id":"a","name":"Phone"}]}"#.utf8))
        #expect(capture.selectedID == "a")
        capture.receive(kind: 74, data: Data(#"{"devices":[]}"#.utf8))
        #expect(capture.message.contains("no longer running"))
        #expect(!capture.inputAllowed)
        #expect(capture.image == nil)
        capture.receive(kind: 74, data: Data(#"{"error":"Bridge unavailable"}"#.utf8))
        #expect(capture.message == "Bridge unavailable")
    }

    @Test @MainActor func liveDirectBridgeWhenRequested() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let device = environment["HERM_SIMULATOR_TEST_DEVICE"],
            let platform = SessionSimulatorPlatform(rawValue: environment["HERM_SIMULATOR_TEST_PLATFORM"] ?? "")
        else { return }
        let capture = SessionSimulatorCapture()
        defer { capture.stop() }
        capture.refresh(platform, preferredID: device)
        for _ in 0..<300 {
            if capture.image != nil || !capture.isLoading { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(capture.image != nil, "\(capture.message)")
        #expect(capture.inputAllowed)
        capture.stop()
        #expect(capture.image == nil)
        #expect(!capture.inputAllowed)
    }

    @Test @MainActor func onlyLiveOwnedToolCompletionOpensSimulator() throws {
        let session = "simulator-" + UUID().uuidString
        let model = DockModel(initialSessionID: session, rpcClient: SimulatorTestRPC())
        let key = WorkspaceIdentity.session(model)
        let data = try JSONSerialization.data(withJSONObject: [
            "schema": "herm.simulator.v1", "status": "ready", "platform": "ios",
            "device_id": "uuid", "device_name": "Phone", "host": ProcessInfo.processInfo.hostName,
        ])
        let result = try #require(String(data: data, encoding: .utf8))
        let payload: [String: Any] = [
            "tool_id": "launch", "name": "herm_simulator", "args": ["action": "launch"], "result": result,
        ]
        model.handleEvent("tool.start", params: ["session_id": session, "payload": payload])
        model.handleEvent("tool.complete", params: ["session_id": "other", "payload": payload])
        #expect(SessionSimulatorLaunchStore.shared.request(for: key, platform: .ios) == nil)
        model.handleEvent(
            "tool.complete", params: ["session_id": session, "payload": payload, "herm_trace_replayed": true])
        #expect(SessionSimulatorLaunchStore.shared.request(for: key, platform: .ios) == nil)
        var live = payload
        live["tool_id"] = "live-launch"
        model.handleEvent("tool.start", params: ["session_id": session, "payload": live])
        model.handleEvent("tool.complete", params: ["session_id": session, "payload": live])
        #expect(SessionSimulatorLaunchStore.shared.request(for: key, platform: .ios)?.callID == "live-launch")
    }

}

@MainActor
private final class SimulatorTestRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func close() {}
}
