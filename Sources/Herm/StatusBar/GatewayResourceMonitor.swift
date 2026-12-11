import Combine
import Foundation

/// An in-memory projection scoped to the owning gateway transport, never the Mac.
@MainActor @Observable
final class GatewayResourceMonitor {
    struct Source: Hashable {
        let id: ObjectIdentifier
        let endpoint: GatewayConnectionSettings.Endpoint

        @MainActor init(_ gateway: DockModel) {
            id = ObjectIdentifier(gateway.controlRPCClient)
            endpoint = gateway.gatewaySettings.endpoint
        }
    }

    struct Reading: Identifiable {
        let id: Source
        let name: String
        let resources: HermesGatewayResources?
        let isStale: Bool
        let isConnected: Bool

        static func peak(in readings: [Self]) -> HermesGatewayResources.Metric? {
            readings.filter { !$0.isStale }.compactMap { $0.resources?.peak }
                .max { $0.fraction < $1.fraction }
        }
    }

    private struct Sample: Equatable {
        let resources: HermesGatewayResources
        var isStale: Bool
    }

    private var samples: [Source: Sample] = [:]
    private(set) var connected: Set<Source> = []

    func updateConnections(_ connections: [Source: Bool]) {
        let next = Set(connections.filter(\.value).keys)
        if next != connected { connected = next }
        for source in samples.keys {
            if connections[source] == nil {
                samples.removeValue(forKey: source)
            } else if !next.contains(source), samples[source]?.isStale == false {
                samples[source]?.isStale = true
            }
        }
    }

    func readings(for gateways: [DockModel]) -> [Reading] {
        gateways.map { gateway in
            let source = Source(gateway)
            let sample = samples[source]
            let isConnected = connected.contains(source)
            return .init(
                id: source, name: gateway.gatewaySettings.name, resources: sample?.resources,
                isStale: sample?.isStale == true || !isConnected, isConnected: isConnected)
        }
    }

    static func connections(for gateways: [DockModel]) -> AnyPublisher<[Source: Bool], Never> {
        Publishers.MergeMany(
            gateways.map { gateway in
                let source = Source(gateway)
                return gateway.$isHermesConnected.removeDuplicates().map { (source, $0) }
            }
        )
        .scan([Source: Bool]()) { previous, connection in
            var next = previous
            next[connection.0] = connection.1
            return next
        }
        // MergeMany sends each current value in turn when the source list changes.
        .filter { $0.count == gateways.count }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    func monitor(_ gateways: [DockModel], connected sources: Set<Source>) async {
        guard !Task.isCancelled else { return }
        if sources.isEmpty {
            markReadingsStale()
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for gateway in gateways {
                let source = Source(gateway)
                guard sources.contains(source) else { continue }
                group.addTask { await self.poll(source, gateway: gateway) }
            }
        }
    }

    func markReadingsStale() {
        for source in samples.keys where samples[source]?.isStale == false {
            samples[source]?.isStale = true
        }
    }

    private func poll(_ source: Source, gateway: DockModel) async {
        let client = gateway.controlRPCClient
        while !Task.isCancelled, connected.contains(source) {
            let delay: Duration
            do {
                let resources = try await HermesGatewayResources.read(from: client)
                guard !Task.isCancelled, connected.contains(source) else { return }
                let sample = Sample(resources: resources, isStale: false)
                if samples[source] != sample { samples[source] = sample }
                delay = .seconds(30)
            } catch {
                guard !Task.isCancelled, connected.contains(source) else { return }
                if samples[source]?.isStale == false { samples[source]?.isStale = true }
                // Older or restricted gateways may not expose this route.
                delay = .seconds(120)
            }
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }
}
