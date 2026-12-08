import Foundation
import Testing

@testable import Herm

extension GatewayConnectionTests {
    @Test func nativeStoredSessionRead() async throws {
        let authority = try #require(HermesLocalGatewayAttach.ExpectedProfileAuthority("/scratch/default"))
        for mode in ["list", "list-refused", "list-malformed"] {
            let (peer, output, port) = try LocalGatewayOwnerFixture.startPeer(mode)
            let receipt = try LocalGatewayOwnerFixture.receipt(port: port)
            var launches = 0
            let gateway = HermesGateway(
                connectionSettings: GatewayConnectionSettings(),
                nativeStaging: .init(
                    profile: "default", expectedProfileAuthority: authority,
                    discover: { (0, receipt) }, onLegacyStart: { launches += 1 }))
            try await gateway.connect()
            let identity = try #require(gateway.nativeIdentity)
            let wrong = HermesGateway.NativeOwnerIdentity(
                endpoint: identity.endpoint, profileID: identity.profileID, instanceID: identity.instanceID,
                authorityEpoch: identity.authorityEpoch + 1, generation: identity.generation)
            #expect(!gateway.isCurrentNativeIdentity(wrong))
            let wrongGeneration = HermesGateway.NativeOwnerIdentity(
                endpoint: identity.endpoint, profileID: identity.profileID, instanceID: identity.instanceID,
                authorityEpoch: identity.authorityEpoch, generation: identity.generation + 1)
            #expect(!gateway.isCurrentNativeIdentity(wrongGeneration))
            func page(cursor: String? = nil) async throws -> [String: Any] {
                var params: [String: Any] = ["scope": "stored", "limit": 2]
                params["cursor"] = cursor
                return try await gateway.request("session.list", params: params)
            }
            if mode == "list" {
                let first = try await page()
                #expect(gateway.isCurrentNativeIdentity(identity))
                #expect(first["scope"] as? String == "stored")
                let rows = try #require(first["sessions"] as? [[String: Any]])
                #expect(rows.compactMap { $0["id"] as? String } == ["root", "second"])
                #expect(rows.compactMap { $0["message_count"] as? Int } == [7, 3])
                #expect(rows.first?["resolved_id"] as? String == "tip")
                let cursor = try #require(first["next_cursor"] as? String)
                #expect(cursor == "opaque-next")
                let final = try await page(cursor: cursor)
                #expect((final["sessions"] as? [[String: Any]])?.isEmpty == true && final["next_cursor"] is NSNull)
            } else {
                await #expect(throws: (any Error).self) { _ = try await page() }
            }
            gateway.close()
            #expect(!gateway.isCurrentNativeIdentity(identity))
            let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            peer.waitUntilExit()
            #expect(peer.terminationStatus == 0)
            #expect(result.contains(mode == "list" ? "lists=2" : "lists=1"))
            #expect(launches == 0)
        }
    }
}
