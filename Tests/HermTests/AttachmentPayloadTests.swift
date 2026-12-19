import Foundation
import Testing

@testable import Herm

struct AttachmentPayloadTests {
    @Test func canonicalImagesAreExplicitAndUnusableReferencesCannotBecomeTextOnlyTurns() throws {
        let sendID = UUID()
        let first = try HermesPromptImage(
            receipt: ["attached": true, "path": "/cache/first.png", "mime": "image/png"], requiresReference: true)
        let second = try HermesPromptImage(
            receipt: ["attached": true, "path": "/cache/second.jpg", "mime": "image/jpeg"], requiresReference: false)
        let wire = try HermesPromptImage.submissionFields([first, second], sendID: sendID)
        #expect(wire["submission_id"] as? String == sendID.uuidString)
        #expect(
            wire["attachments"] as? [[String: String]] == [
                ["path": "/cache/first.png", "mime": "image/png"],
                ["path": "/cache/second.jpg", "mime": "image/jpeg"],
            ])
        #expect(throws: HermesGateway.GatewayError.self) {
            try HermesPromptImage(receipt: ["attached": true, "mime": "image/png"], requiresReference: false)
        }
        #expect(throws: HermesGateway.GatewayError.self) {
            try HermesPromptImage(receipt: ["attached": true, "path": "/cache/missing-mime"], requiresReference: true)
        }
        #expect(throws: HermesGateway.GatewayError.self) {
            try HermesPromptImage.submissionFields([.staged, first], sendID: sendID)
        }
    }

    @Test func batchCountsRepeatedFilesAndRejectsGrowth() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2]).write(to: url)
        let limits = try await AttachmentPayload.preflight([(url, 3), (url, 3)], budget: 4)
        #expect(limits[url] == 2)
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await AttachmentPayload.preflight([(url, 3), (url, 3)], budget: 3)
        }
        try Data([1, 2, 3]).write(to: url)
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await AttachmentPayload.encoded(at: url, maximumBytes: limits[url] ?? 0)
        }
    }

    @Test func encodingPreservesBytesAndRevalidatesTheSizeOnEachRead() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-\(UUID())")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data([0, 1, 2, 127, 128, 255])
        try data.write(to: url)
        let encoded = try await AttachmentPayload.encoded(at: url, maximumBytes: data.count)
        #expect(Data(base64Encoded: encoded) == data)
        try (data + Data([1])).write(to: url)
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await AttachmentPayload.encoded(at: url, maximumBytes: data.count)
        }
        try FileManager.default.removeItem(at: url)
        await #expect(throws: (any Error).self) {
            try await AttachmentPayload.encoded(at: url, maximumBytes: data.count)
        }
    }
}
