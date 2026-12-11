import Foundation

struct HermesGatewayResources: Decodable, Equatable {
    struct Metric: Equatable {
        let fraction: Double
        var usedBytes: Int64?
        var totalBytes: Int64?

        enum Level: Int, Comparable {
            case normal, high, critical, full

            static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
        }

        var level: Level {
            switch fraction {
            case 1...: .full
            case 0.95...: .critical
            case 0.8...: .high
            default: .normal
            }
        }
    }

    let cpu: Metric?
    let memory: Metric?
    let storage: Metric?

    var peak: Metric? { [memory, storage, cpu].compactMap { $0 }.max { $0.fraction < $1.fraction } }

    private enum CodingKeys: String, CodingKey {
        case cpu = "cpu_percent"
        case memory
        case storage = "disk"
    }

    private struct Capacity: Decodable {
        let total: Int64
        var used: Int64?
        var available: Int64?

        func usage(_ used: Int64) -> Metric? {
            guard total > 0, (0...total).contains(used) else { return nil }
            return Metric(fraction: Double(used) / Double(total), usedBytes: used, totalBytes: total)
        }

        var memoryUsage: Metric? {
            // Reclaimable memory counts as available, the same basis as Hermes' RAM percentage.
            guard total > 0, let available, (0...total).contains(available) else { return nil }
            return usage(total - available)
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let percent = try? values.decode(Double.self, forKey: .cpu), (0...100).contains(percent) {
            cpu = Metric(fraction: percent / 100)
        } else {
            cpu = nil
        }
        memory = (try? values.decode(Capacity.self, forKey: .memory))?.memoryUsage
        let disk = try? values.decode(Capacity.self, forKey: .storage)
        storage = disk?.used.flatMap { disk?.usage($0) }
        guard peak != nil else { throw HermesGateway.GatewayError.malformedResponse }
    }

    @MainActor static func read(from client: HermesRPCClientProtocol) async throws -> Self {
        let data = try await client.fetchHTTPData("/api/system/stats", timeout: 8)
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
