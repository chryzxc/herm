import SwiftUI

/// The gateway that owns files a conversation delivers from another host.
@MainActor struct GatewayFiles {
    let model: DockModel
    /// Room members deliver from their own profile; a session uses its current one.
    var memberProfileID: String? = nil

    func file(_ value: String) -> GatewayFile? {
        guard let path = GatewayFile.path(value) else { return nil }
        return GatewayFile(
            client: model.controlRPCClient, path: path, profileID: memberProfileID ?? model.sessionProfileID)
    }
}

/// One file on another host. Its path is a label here, never a path on this Mac.
@MainActor struct GatewayFile {
    let client: HermesRPCClientProtocol
    let path: String
    let profileID: String?

    var name: String { (path as NSString).lastPathComponent }
    var key: String { "\(ObjectIdentifier(client))|\(profileID ?? "")|\(path)" }

    /// The gateway expands `~` itself, so it must not become this Mac's home folder.
    nonisolated static func path(_ value: String) -> String? {
        if value.hasPrefix("file:///") { return URL(string: value)?.path }
        return value.hasPrefix("/") || value.hasPrefix("~/") ? value : nil
    }

    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    var cachedImage: CGImage? { Self.images.object(forKey: key as NSString) }

    func image() async -> CGImage? {
        guard let data = try? await HermesControlRPC(client: client).gatewayFileData(path: path, profileID: profileID),
            let image = await GatewayFilePreviewView.Content.image(
                data, maximumPixelSize: AttachmentThumbnailLoader.maximumPixelSize)
        else { return nil }
        Self.images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    func temporaryCopy() async throws -> URL {
        try await HermesControlRPC(client: client).gatewayFileCopy(path: path, profileID: profileID)
    }

    /// Saves the file into ~/Downloads under a free name and returns it.
    func download() async throws -> URL {
        let copy = try await temporaryCopy()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        return try ArtifactOpener.download(copy.path)
    }
}

/// An image delivered on another host. It takes no space until it has loaded,
/// so the caller keeps a file name beside it.
struct GatewayChatImage: View {
    let file: GatewayFile
    var open: ((CGImage) -> Void)? = nil
    @State private var loaded: CGImage?

    var body: some View {
        Group {
            if let image = loaded ?? file.cachedImage {
                if let open {
                    Button {
                        open(image)
                    } label: {
                        picture(image)
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityLabel("Open image \(file.name)")
                } else {
                    picture(image).accessibilityLabel(file.name)
                }
            } else {
                // A zero-height view still runs the load; an empty branch would not.
                Color.clear.frame(height: 0)
            }
        }
        // ponytail: every mount rereads the file, because agents overwrite images in place.
        // Revalidate by ETag if that traffic matters on slow gateways.
        .task(id: file.key) {
            loaded = nil
            let image = await file.image()
            if !Task.isCancelled { loaded = image }
        }
    }

    private func picture(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 2).resizable().scaledToFit()
            .frame(
                maxWidth: min(420, CGFloat(image.width) / 2),
                maxHeight: min(420, CGFloat(image.height) / 2), alignment: .topLeading
            )
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
    }
}

/// A video on another host is fetched only when the user asks for it.
/// ponytail: whole-file fetch, bounded by the gateway's download limit. Stream
/// `/api/files/stream` through a ticket if longer recordings must play in place.
struct GatewayChatVideo: View {
    let file: GatewayFile
    @State private var request: UUID?
    @State private var copy: URL?
    @State private var failure: String?

    var body: some View {
        Group {
            if let copy {
                ChatVideoPreview(url: copy, playsOnAppear: true).id(copy)
            } else {
                VStack(spacing: DockSpacing.control) {
                    Button {
                        request = UUID()
                    } label: {
                        DockIconLabel(request == nil ? "Load video" : "Loading video…", icon: .play)
                    }
                    .buttonStyle(.dockSecondary)
                    .disabled(request != nil)
                    if let failure {
                        Text(failure).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dockWell()
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: 420)
            }
        }
        .task(id: request) {
            guard request != nil else { return }
            failure = nil
            do {
                copy = try await file.temporaryCopy()
            } catch  where !Task.isCancelled {
                failure = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            } catch {}
            if !Task.isCancelled { request = nil }
        }
        .onChange(of: file.key) {
            request = nil
            copy = nil
            failure = nil
        }
    }
}

struct GatewayDownloadButton: View {
    let file: GatewayFile
    @State private var request: UUID?
    @State private var status: String?

    var body: some View {
        HStack(spacing: DockSpacing.tight) {
            DockIconButton(icon: .downloadSimple, label: "Download \(file.name)") { request = UUID() }
                .disabled(request != nil)
            if let status {
                Text(status).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
        }
        .task(id: request) {
            guard request != nil else { return }
            status = "Downloading…"
            do {
                let saved = try await file.download()
                status = "Saved to Downloads"
                ExternalOpen.reveal([saved])
            } catch  where !Task.isCancelled {
                status = "Download failed: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
            } catch {
                status = nil
            }
            if !Task.isCancelled { request = nil }
        }
        .onChange(of: file.key) {
            request = nil
            status = nil
        }
    }
}
