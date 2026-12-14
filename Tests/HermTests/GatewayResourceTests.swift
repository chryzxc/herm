import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct GatewayResourceTests {
    @Test func readsCPUAndCapacityFromTheSystemStatsEndpoint() async throws {
        let client = StatsClient(
            """
            {
              "cpu_percent": 25.5,
              "memory": {"total": 1000, "available": 200, "used": 600, "percent": 80},
              "disk": {"total": 2000, "used": 1900, "free": 100, "percent": 95}
            }
            """)
        let stats = try await HermesGatewayResources.read(from: client)

        #expect(client.paths == ["/api/system/stats"])
        #expect(stats.cpu?.fraction == 0.255)
        #expect(stats.memory?.usedBytes == 800)
        #expect(stats.memory?.level == .high)
        #expect(stats.storage?.totalBytes == 2000)
        #expect(stats.peak?.level == .critical)
    }

    @Test func partialAndInvalidMetricsNeverBecomeZeroUsage() throws {
        let stats = try decode(
            """
            {"cpu_percent": true, "memory": {"total": 0, "available": 0}, "disk": {"total": 10, "used": 10}}
            """)
        #expect(stats.cpu == nil)
        #expect(stats.memory == nil)
        #expect(stats.storage?.level == .full)
        #expect(throws: (any Error).self) { try decode(#"{"psutil":false,"cpu_percent":120}"#) }
        #expect(try decode(#"{"cpu_percent":0}"#).peak?.fraction == 0)
    }

    @Test(arguments: [0.0, 79.9, 80, 94.9, 95, 99.9, 100])
    func capacityThresholds(percent: Double) throws {
        let metric = try #require(decode("{\"cpu_percent\":\(percent)}").peak)
        let expected: HermesGatewayResources.Metric.Level =
            percent < 80 ? .normal : percent < 95 ? .high : percent < 100 ? .critical : .full
        #expect(metric.level == expected)
    }

    @Test func monitorsEveryGatewayClientAndExcludesDisconnectedReadingsFromPeak() async throws {
        let domain = "GatewayResourceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let modes: [GatewayConnectionSettings.Mode] = [.local, .remote, .ssh, .cloud]
        let clients = [43, 55, 78, 97].map { StatsClient("{\"cpu_percent\":\($0)}") }
        let gateways = zip(modes, clients).map { mode, client in
            DockModel(
                defaults: defaults, loadArchives: false, rpcClient: client,
                secondaryGatewaySettings: .init(name: mode.label, mode: mode))
        }
        for gateway in gateways { gateway.isHermesConnected = true }
        let monitor = GatewayResourceMonitor()
        let observation = GatewayResourceMonitor.connections(for: gateways).sink { monitor.updateConnections($0) }
        defer { observation.cancel() }
        #expect(monitor.connected.count == 4)
        var tasks = gateways.map { gateway in Task { await monitor.monitor(gateway, source: .init(gateway)) } }
        defer { for task in tasks { task.cancel() } }

        for _ in 0..<100 {
            if monitor.readings(for: gateways).allSatisfy({ $0.resources != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clients.allSatisfy { $0.paths == ["/api/system/stats"] })
        #expect(GatewayResourceMonitor.Reading.peak(in: monitor.readings(for: gateways))?.fraction == 0.97)

        gateways[3].isHermesConnected = false
        let readings = monitor.readings(for: gateways)
        #expect(readings[3].isStale)
        #expect(readings[3].resources?.cpu?.fraction == 0.97)
        #expect(GatewayResourceMonitor.Reading.peak(in: readings)?.fraction == 0.78)

        tasks[3].cancel()
        gateways[3].isHermesConnected = true
        tasks[3] = Task { await monitor.monitor(gateways[3], source: .init(gateways[3])) }
        for _ in 0..<100 where clients[3].paths.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(clients.map { $0.paths.count } == [1, 1, 1, 2])
    }

    @Test func peakSummaryNamesOnlyCurrentResources() throws {
        let gateway = DockModel(loadArchives: false, rpcClient: StatsClient("{}"))
        let stats = try decode(#"{"cpu_percent":100}"#)
        let stale = GatewayResourceMonitor.Reading(
            id: .init(gateway), name: "Backup", resources: stats, isStale: true, isConnected: true)
        #expect(GatewayResourcePreview.peakSummary(in: [stale]) == nil)

        let peer = DockModel(loadArchives: false, rpcClient: StatsClient("{}"))
        let capacity = try decode(#"{"cpu_percent":20,"disk":{"total":100,"used":91}}"#)
        let current = GatewayResourceMonitor.Reading(
            id: .init(peer), name: "Development", resources: capacity, isStale: false, isConnected: true)
        let storage = try #require(capacity.storage)
        let summary = GatewayResourcePreview.peakSummary(in: [stale, current])
        #expect(summary?.title == "Peak storage \(storage.percentLabel)")
    }

    @Test func renderGatewayResourcePreview() throws {
        guard let path = ProcessInfo.processInfo.environment["HERM_GATEWAY_RESOURCE_SNAPSHOTS"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedTheme = DockThemeRuntime.current
        let savedAppearance = NSApplication.shared.appearance
        defer {
            DockThemeRuntime.current = savedTheme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = savedAppearance
        }

        let current = DockModel(loadArchives: false, rpcClient: StatsClient("{}"))
        let peer = DockModel(loadArchives: false, rpcClient: StatsClient("{}"))
        let offline = DockModel(loadArchives: false, rpcClient: StatsClient("{}"))
        let stats = try decode(
            """
            {
              "cpu_percent": 100,
              "memory": {"total": 25770000000, "available": 5860000000},
              "disk": {"total": 994610000000, "used": 923010000000}
            }
            """)
        let peerStats = try decode(
            """
            {
              "cpu_percent": 0,
              "memory": {"total": 16110000000, "available": 10440000000},
              "disk": {"total": 234040000000, "used": 131870000000}
            }
            """)
        let readings: [GatewayResourceMonitor.Reading] = [
            .init(id: .init(current), name: "Development gateway", resources: stats, isStale: false, isConnected: true),
            .init(id: .init(peer), name: "Linux gateway", resources: peerStats, isStale: false, isConnected: true),
            .init(id: .init(offline), name: "Backup gateway", resources: nil, isStale: true, isConnected: false),
        ]
        for (theme, dark) in [
            (DockThemeID.clean, false), (.clean, true), (.glass, true), (.mono, true), (.island, true), (.slate, true),
        ] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance =
                theme == .island ? DockThemeStore.notchAppearance : NSAppearance(named: dark ? .darkAqua : .aqua)
            let renderer = ImageRenderer(
                content: GatewayResourcePreview(readings: readings).dockPresentationSurface()
                    .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 2
            let tiff = try #require(renderer.nsImage?.tiffRepresentation)
            let bitmap = try #require(NSBitmapImageRep(data: tiff))
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("gateway-resources-\(theme)-\(dark).png"))
        }
    }

    private func decode(_ json: String) throws -> HermesGatewayResources {
        try JSONDecoder().decode(HermesGatewayResources.self, from: Data(json.utf8))
    }

    private final class StatsClient: HermesRPCClientProtocol {
        var onEvent: ((String, [String: Any]) -> Void)?
        private(set) var paths: [String] = []
        let response: Data

        init(_ json: String) { response = Data(json.utf8) }
        func connect() async throws {}
        func close() {}
        func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }

        func fetchHTTPData(_ path: String, timeout: TimeInterval) async throws -> Data {
            paths.append(path)
            return response
        }
    }
}
