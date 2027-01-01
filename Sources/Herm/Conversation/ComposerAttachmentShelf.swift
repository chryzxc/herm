import QuickLook
import SwiftUI

struct ComposerStartActions: View {
    let attach: () -> Void
    let prompts: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ZStack {
                    DockIcon(.fileText, size: 22, color: .dockSecondaryText).rotationEffect(.degrees(-14))
                    DockIcon(.paperclip, size: 14, color: .dockAccent).offset(x: 9, y: 5)
                }
                .frame(width: 34).accessibilityHidden(true)
                Text("Drop files into your message").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                Spacer(minLength: 4)
                actions
            }
            HStack(spacing: 6) {
                DockIcon(.paperclip, size: 16, color: .dockAccent).accessibilityHidden(true)
                actions
            }
            VStack(alignment: .leading, spacing: 4) { actions }
        }
        .buttonStyle(.dockSecondary)
    }

    @ViewBuilder private var actions: some View {
        Button("Attach files", icon: .paperclip, action: attach)
        Button("Saved prompts", icon: .quotes, action: prompts)
    }
}

struct ComposerAttachmentShelf: View {
    let images: [ImageAttachment]
    let contexts: [ChatContext]
    let pdfs: [URL]
    /// Nil while the new-chat bar above already names the gateway and bot.
    let destination: String?
    let extracting: Set<UUID>
    let insertPrompt: ((String) -> Void)?
    let inspect: (ChatContext) -> Void
    let extract: (ImageAttachment) -> Void
    let removeImage: (ImageAttachment) -> Void
    let removeContext: (ChatContext) -> Void
    let removePDF: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var compact = false
    @State private var preview: URL?

    private var itemCount: Int { images.count + contexts.count + pdfs.count }

    var body: some View {
        let layout =
            compact || itemCount > 1
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if images.count > 1 {
                HStack(spacing: 6) {
                    Button {
                        withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            if !expanded {
                                HStack(spacing: -10) {
                                    ForEach(images.prefix(3)) { image in
                                        image.composerThumbnail(maximumPixelSize: 64)
                                            .frame(width: 26, height: 26)
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                    }
                                }
                                .accessibilityHidden(true)
                            }
                            Text("\(images.count) images").dockFont(.body, weight: .medium)
                            DockIcon(.caretRight, size: 10).rotationEffect(.degrees(expanded ? 90 : 0))
                        }
                        .frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityLabel("\(images.count) images")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .help(expanded ? "Collapse images" : "Inspect images")
                    if !expanded {
                        ComposerImagePreparation(images: images)
                        if images.contains(where: { extracting.contains($0.id) }) {
                            DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Reading image text")
                        }
                    }
                    if let insertPrompt { ImageDraftOptions(insert: insertPrompt) }
                    Spacer(minLength: 0)
                    route.layoutPriority(-1)
                }
            }
            if expanded || images.count == 1 || !contexts.isEmpty || !pdfs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        if expanded || images.count == 1 {
                            ForEach(images) { image in
                                ComposerImageItem(
                                    image: image, reading: extracting.contains(image.id),
                                    insertPrompt: images.count == 1 ? insertPrompt : nil,
                                    preview: { preview = image.fileURL }, extract: { extract(image) },
                                    remove: { removeImage(image) })
                            }
                        }
                        ForEach(contexts) { context in
                            ComposerFileItem(
                                title: context.title,
                                kind: context.kind == .general ? "Context" : context.kind.rawValue.capitalized,
                                icon: context.kind == .file ? .fileText : .chatCircleText,
                                preview: { inspect(context) }, remove: { removeContext(context) })
                        }
                        ForEach(pdfs, id: \.self) { url in
                            ComposerFileItem(
                                title: url.lastPathComponent, kind: "PDF", icon: .fileText,
                                preview: { preview = url }, remove: { removePDF(url) })
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 3)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollTargetBehavior(.viewAligned)
                .transition(.identity)
            }
            if images.count < 2 {
                route.layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 480
        } action: {
            compact = $0
        }
        .quickLookPreview($preview)
        .onChange(of: images.map(\.fileURL) + pdfs) { _, urls in
            if let preview, !urls.contains(preview) { self.preview = nil }
            if images.count < 2 { expanded = false }
        }
    }

    @ViewBuilder private var route: some View {
        if let destination {
            HStack(spacing: 5) {
                DockIcon(.globe, size: 12).accessibilityHidden(true)
                Text(destination).dockFont(.metadata).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .frame(maxWidth: compact || itemCount > 1 ? nil : 190, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sending to \(destination)").help("Sending to \(destination)")
        }
    }
}

private struct ComposerFileItem: View {
    let title: String
    let kind: String
    let icon: Ph
    let preview: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: preview) {
                HStack(spacing: 8) {
                    DockIcon(icon, size: 16, color: .dockAccent)
                    Text(title).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1).truncationMode(icon == .fileText ? .middle : .tail)
                        .frame(maxWidth: 208, alignment: .leading)
                }
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover).accessibilityLabel("Preview \(kind): \(title)").help("Preview \(kind): \(title)")
            ComposerAttachmentRemoveButton(label: "Remove \(title)", action: remove)
        }
        .composerAttachment()
    }
}

private struct ComposerImageItem: View {
    let image: ImageAttachment
    let reading: Bool
    let insertPrompt: ((String) -> Void)?
    let preview: () -> Void
    let extract: () -> Void
    let remove: () -> Void
    @State private var staged = false
    @State private var failed = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: preview) {
                image.composerThumbnail(maximumPixelSize: 168)
                    .frame(width: 80, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover).disabled(image.staging != nil && !staged)
            .accessibilityLabel("Preview \(image.fileName)").help("Preview \(image.fileName)")
            VStack(alignment: .leading, spacing: 3) {
                Text(image.fileName).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 124, alignment: .leading)
                if reading {
                    Text("Reading text…").dockFont(.metadata)
                } else {
                    ImageDraftOptions(extract: extract, insert: insertPrompt)
                }
                if image.staging != nil, !staged {
                    Text(failed ? "Preview unavailable" : "Preparing…").dockFont(.metadata)
                }
            }
            ComposerAttachmentRemoveButton(label: "Remove \(image.fileName)", action: remove)
        }
        .composerAttachment()
        .dockContextMenu {
            Button("Insert text from image", icon: .textT, action: extract).disabled(reading)
        }
        .task(id: image.id) {
            do {
                try await image.waitForStaging()
                staged = true
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
