import Combine
import Foundation
import Network

@MainActor
final class HermNetworkPath: ObservableObject {
    enum Status: Equatable, Sendable {
        case checking, online, offline, constrained

        init(path: NWPath) {
            if path.status == .satisfied {
                self = path.isConstrained ? .constrained : .online
            } else {
                self = path.status == .unsatisfied ? .offline : .checking
            }
        }
    }

    static let shared = HermNetworkPath(monitor: NWPathMonitor())
    @Published private(set) var status: Status = .checking

    init(monitor: NWPathMonitor? = nil) {
        self.monitor = monitor
        monitor?.pathUpdateHandler = { [weak self] path in
            let status = Status(path: path)
            DispatchQueue.main.async { [weak self] in self?.update(status) }
        }
        monitor?.start(queue: DispatchQueue(label: "herm.network-path"))
    }

    private let monitor: NWPathMonitor?

    deinit { monitor?.cancel() }

    func update(_ status: Status) {
        if self.status != status { self.status = status }
    }

    func blocks(_ gateway: GatewayConnectionSettings) -> Bool {
        status == .offline && Self.requiresNetwork(gateway)
    }

    static func requiresNetwork(_ gateway: GatewayConnectionSettings) -> Bool {
        switch gateway.endpoint {
        case .local: return false
        case .ssh(let host, _, _, _, _): return !Self.isLoopback(host)
        case .url(let value):
            return !Self.isLoopback((try? GatewayConnectionSettings.normalizedURL(value))?.host)
        }
    }

    private static func isLoopback(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }
}
