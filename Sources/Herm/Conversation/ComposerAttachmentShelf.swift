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
    let destination: String
    let extracting: Set<UUID>
    let inspect: (ChatContext) -> Void
    let extract: (ImageAttachment) -> Void
    let removeImage: (ImageAttachment) -> Void
    let removeContext: (ChatContext) -> Void
    let removePDF: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var preview: URL?

    private var itemCount: Int { images.count + contexts.count + pdfs.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if images.count > 1 {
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
                } else {
                    DockIcon(.paperclip, size: 12, color: .dockSecondaryText)
                    if itemCount > 1 {
                        Text("\(itemCount) attachments").dockFont(.body, weight: .medium).fixedSize()
                    }
                }
                Text(destination).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(-1).help(destination)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if expanded || images.count == 1 || !contexts.isEmpty || !pdfs.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        if expanded || images.count == 1 {
                            ForEach(images) { image in
                                ComposerImageItem(
                                    image: image, reading: extracting.contains(image.id),
                                    preview: { preview = image.fileURL }, extract: { extract(image) },
                                    remove: { removeImage(image) })
                            }
                        }
                        ForEach(contexts) { context in
                            ComposerFileItem(
                                title: context.title, kind: context.kind.rawValue.capitalized,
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
                .transition(.opacity)
            }
        }
        .quickLookPreview($preview)
        .onChange(of: images.map(\.fileURL) + pdfs) { _, urls in
            if let preview, !urls.contains(preview) { self.preview = nil }
            if images.count < 2 { expanded = false }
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
                    DockIcon(icon, size: 21, color: .dockAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                        Text(kind).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .leading)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover).accessibilityLabel("Preview \(kind): \(title)").help("Preview \(title)")
            ComposerAttachmentRemoveButton(label: "Remove \(title)", action: remove)
        }
        .composerAttachment()
    }
}

private struct ComposerImageItem: View {
    let image: ImageAttachment
    let reading: Bool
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
                    Button("Add text", icon: .textT, action: extract).buttonStyle(.dockLink)
                        .accessibilityLabel("Add text from \(image.fileName) to message")
                }
                if image.staging != nil, !staged {
                    Text(failed ? "Preview unavailable" : "Preparing…").dockFont(.metadata)
                }
            }
            ComposerAttachmentRemoveButton(label: "Remove \(image.fileName)", action: remove)
        }
        .composerAttachment()
        .contextMenu {
            Button("Add Text from Image to Message", icon: .textT, action: extract).disabled(reading)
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
