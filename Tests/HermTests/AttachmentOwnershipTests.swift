import AppKit
import Foundation
import Testing

@testable import Herm

@MainActor
struct AttachmentOwnershipTests {
    @Test func cleanupPreservesSelectedTemporaryFilesAndDeletesOwnedPastes() async throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("selected-\(UUID()).png")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = DockModel(approvalSoundPlayer: {})
        defer { model.shutdown() }
        model.stageImageFile(at: url)
        model.removePendingImage(try #require(model.pendingImages.first))
        #expect(try Data(contentsOf: url) == data)
        #expect(model.stageImage(try #require(NSImage(data: data))))
        let pasted = try #require(model.pendingImages.first)
        #expect(pasted.ownsTemporaryFile)
        model.clearPendingImages()
        _ = await pasted.staging?.result
        #expect(!FileManager.default.fileExists(atPath: pasted.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func clipboardThumbnailsStaySmallAndKeepTheFullImageForSending() async throws {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 512, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4096, bitsPerPixel: 32))
        let model = DockModel(approvalSoundPlayer: {})
        defer {
            model.clearPendingImages()
            model.shutdown()
        }
        for format in [NSBitmapImageRep.FileType.png, .tiff] {
            let bytes = try #require(rep.representation(using: format, properties: [:]))
            let image = try #require(NSImage(data: bytes))
            #expect(
                model.stageImage(image, pngData: format == .png ? bytes : nil, tiffData: format == .tiff ? bytes : nil))
            let item = try #require(model.pendingImages.last)
            let preview = try #require(await item.pasteThumbnail?.value)
            #expect(preview.width == 168)
            #expect(preview.height == 84)
            try await item.waitForStaging()
            let saved = try Data(contentsOf: item.fileURL)
            let full = try #require(NSBitmapImageRep(data: saved))
            #expect(full.pixelsWide == 1024)
            #expect(full.pixelsHigh == 512)
        }
    }

    @Test func pastedPNGIsStagedWithoutReencoding() async throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 16, bitsPerPixel: 32))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let model = DockModel(approvalSoundPlayer: {})
        defer { model.shutdown() }
        #expect(model.stageImage(try #require(NSImage(data: png)), pngData: png))
        let staged = try #require(model.pendingImages.first)
        try await staged.waitForStaging()
        #expect(try Data(contentsOf: staged.fileURL) == png)
        let saved = try await AttachmentPayload.savedPNG(at: staged.fileURL)
        #expect(saved == png)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = QuickDraftStore(directory: directory)
        var record = QuickDraftRecord(destination: QuickDestination(profileID: model.profileScopeID), text: "Example")
        record.files.append(try await store.pasteImage(saved))
        model.clearPendingImages()
        do {
            try await model.restoreSavedPrompt(record) { false }
            Issue.record("A changed destination must reject restoration")
        } catch is CancellationError {}
        #expect(model.pendingImages.isEmpty && model.draft.isEmpty)
        try await model.restoreSavedPrompt(record)
        let restored = try #require(model.pendingImages.first)
        try await restored.waitForStaging()
        #expect(try Data(contentsOf: restored.fileURL) == png)
        #expect(model.draft == "Example")
        // Without clipboard bytes the image is still encoded to a readable PNG.
        #expect(model.stageImage(try #require(NSImage(data: png))))
        try await model.pendingImages.last?.waitForStaging()
        #expect(NSImage(contentsOf: try #require(model.pendingImages.last).fileURL) != nil)
        model.clearPendingImages()
    }
}
