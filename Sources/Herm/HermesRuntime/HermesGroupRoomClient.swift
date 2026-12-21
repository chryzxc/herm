import Foundation

/// A gateway may be attached through a named profile while its older rooms belong
/// to the default profile. Keep the route with the room, including for later writes.
@MainActor
final class HermesGroupRoomClient: HermesRPCClientProtocol {
    private let base: HermesRPCClientProtocol
    var defaultRoomIDs: Set<String> = []

    init(_ base: HermesRPCClientProtocol) { self.base = base }

    var nativeVerified: Bool { base.nativeVerified }
    var onEvent: ((String, [String: Any]) -> Void)? {
        get { base.onEvent }
        set { base.onEvent = newValue }
    }
    func connect() async throws { try await base.connect() }
    func close() { base.close() }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        var routed = params
        if method.hasPrefix("groups."), method != HermesFeatureIDs.ID.groupsCreate.rawValue,
            params["profile"] == nil, let id = params["room_id"] as? String, defaultRoomIDs.contains(id)
        {
            routed["profile"] = "default"
        }
        return try await base.request(method, params: routed)
    }

    /// Read every page before publishing either the inventory or its routes.
    func inventory(profile: String?, current: () -> Bool) async throws -> [GroupRoom] {
        var rooms: [GroupRoom] = []
        var ids = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard current() else { throw CancellationError() }
            var params: [String: Any] = [:]
            params["profile"] = profile
            if offset > 0 { params["offset"] = offset }
            let result = try await base.request(HermesFeatureIDs.ID.groupsList.rawValue, params: params)
            guard let rows = result["rooms"] as? [[String: Any]] else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            for row in rows {
                guard let id = row["room_id"] as? String, !id.isEmpty else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                if row["disbanded_at"] as? Double != nil { continue }
                guard let room = GroupRoom(row) else { throw HermesGateway.GatewayError.malformedResponse }
                if ids.insert(id).inserted { rooms.append(room) }
            }
            guard let next = result["next_offset"], !(next is NSNull) else { break }
            guard let value = next as? Int, value > offset else { throw HermesGateway.GatewayError.malformedResponse }
            offset = value
        }
        return rooms
    }
}
