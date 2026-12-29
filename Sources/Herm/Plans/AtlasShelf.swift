import QuickLook
import SwiftUI

struct AtlasShelf: View {
    let model: DockModel
    let library: AtlasLibrary
    let project: String
    @Binding var sources: AtlasSources
    @State private var expanded: ArtifactRecord?
    @State private var quickLook: URL?
    @State private var pinnedOnly = false
    @Namespace private var zoom
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var groups: [ArtifactRecord] {
        library.groups.filter { record in
            (project.isEmpty || library.projects[record.sessionID] == project)
                && (!pinnedOnly || library.index.versions(of: record).contains { pinned($0) })
        }
    }

    var body: some View {
        ZStack {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Toggle("Pinned groups only", isOn: $pinnedOnly)
                        if groups.isEmpty { Text("No matching outputs in this profile and project.") }
                        ForEach(groups) { group in
                            let revisions = library.index.versions(of: group)
                            Text("\(group.sessionTitle) · \(revisions.count) version(s)").dockFont(.metadata)
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(revisions) { record in
                                        VStack(alignment: .leading, spacing: 6) {
                                            Button {
                                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                                    expanded = record
                                                }
                                            } label: {
                                                if expanded?.id == record.id {
                                                    Color.clear.frame(width: 176, height: 92)
                                                } else {
                                                    AtlasThumbnail(record: record, model: model)
                                                        .frame(width: 176, height: 92).clipped()
                                                        .matchedGeometryEffect(id: record.id, in: zoom)
                                                }
                                            }.buttonStyle(.dockHover).focused($focused, equals: record.id)
                                                .accessibilityLabel(
                                                    "Preview \(record.label), \(record.timestamp.formatted())")
                                            Text(record.label).lineLimit(1)
                                            Text(record.timestamp.formatted()).dockFont(.metadata)
                                            actions(record)
                                        }.frame(width: 182).id(record.id)
                                    }
                                }
                            }
                            Divider()
                        }
                    }.padding(16)
                }
                .accessibilityHidden(expanded != nil)
                .disabled(expanded != nil)
                .onChange(of: expanded?.id) { old, new in
                    if new == nil, let old {
                        if pinnedOnly
                            && !groups.contains(where: { group in
                                library.index.versions(of: group).contains { $0.id == old }
                            })
                        {
                            pinnedOnly = false
                        }
                        Task { @MainActor in
                            await Task.yield()
                            reader.scrollTo(old, anchor: .center)
                            await Task.yield()
                            if expanded == nil { focused = old }
                        }
                    }
                }
            }
            if let expanded {
                VStack(alignment: .leading) {
                    HStack {
                        Button("Close preview") {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { self.expanded = nil }
                        }.buttonStyle(.dockSecondary).keyboardShortcut(.cancelAction)
                        Text(expanded.label).lineLimit(1)
                        Spacer()
                        actions(expanded)
                    }
                    ScrollView {
                        AtlasPreview(record: expanded, model: model).frame(maxWidth: .infinity, minHeight: 380)
                    }
                }.padding(16).background(Color.dockCanvas)
                    .matchedGeometryEffect(id: expanded.id, in: zoom)
            }
        }.quickLookPreview($quickLook)
            .onChange(of: project) { expanded = nil }
    }

    private func key(_ record: ArtifactRecord) -> UUID? {
        sources.outputs.first { $0.value.id == record.id }?.key
    }

    private func pinned(_ record: ArtifactRecord) -> Bool {
        key(record).flatMap { sources.board.card($0)?.pinned } == true
    }

    private func place(_ record: ArtifactRecord) -> UUID? {
        guard let session = library.sessions.first(where: { $0.scopedID == record.scopedSessionID }) else { return nil }
        return sources.output(record, session: session, gateway: library.gateway)
    }

    private func actions(_ record: ArtifactRecord) -> some View {
        let selected = key(record).map { sources.board.selection.contains($0) } == true
        return HStack(spacing: 6) {
            Button(selected ? "Deselect" : "Select") {
                guard let id = place(record) else { return }
                if selected {
                    sources.board.selection.removeAll { $0 == id }
                } else {
                    sources.board.selection.append(id)
                }
            }.buttonStyle(.dockSecondary).help("Select this version for the board or a new draft")
            Button(pinned(record) ? "Unpin" : "Pin") {
                if let id = place(record), let index = sources.board.cards.firstIndex(where: { $0.id == id }) {
                    sources.board.cards[index].pinned.toggle()
                }
            }.buttonStyle(.dockSecondary)
            if model.sharesMacWorkspace, let file = record.inspectorFileURL {
                Button {
                    quickLook = file
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.dockHover).accessibilityLabel("Quick Look").help("Quick Look")
            }
        }
    }

}

struct AtlasThumbnail: View {
    let record: ArtifactRecord
    let model: DockModel

    var body: some View {
        if record.kind == .image, let url = ArtifactOpener.url(record.value),
            url.scheme == "data" || (url.isFileURL && model.sharesMacWorkspace)
        {
            ArtifactImagePreview(url: url, maximumPixelSize: 96) { Image(systemName: "photo") }
        } else if let generated = record.generated {
            Text(generated.surface.plainText).lineLimit(5).dockFont(.metadata)
        } else {
            Image(systemName: record.kind == .link ? "link" : "doc").font(.title)
        }
    }
}

struct AtlasPreview: View {
    let record: ArtifactRecord
    let model: DockModel
    @State private var text: ArtifactTextPreview.Content?
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let generated = record.generated {
                RichArtifactPreview(model: model, generated: generated).disabled(true).allowsHitTesting(false)
            } else if let url = record.inspectorFileURL
                ?? (record.value.hasPrefix("data:image/") ? URL(string: record.value) : nil)
            {
                if url.isFileURL && !model.sharesMacWorkspace {
                    InspectorFilePreview(url: url, model: model, artifact: record)
                } else if record.kind == .image {
                    Group {
                        if let image {
                            Image(decorative: image, scale: 2).resizable().scaledToFit()
                        } else if failed {
                            Text("Image unavailable")
                        } else {
                            DockLoadingIndicator()
                        }
                    }.task(id: url) {
                        let decoded = await AttachmentThumbnailLoader.shared.image(at: url, maximumPixelSize: 1_040)
                        guard !Task.isCancelled else { return }
                        image = decoded
                        failed = decoded == nil
                    }
                } else {
                    Group {
                        switch text {
                        case .text(let content, let truncated):
                            Text(content + (truncated ? "\n[Preview truncated]" : ""))
                                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        case .binary: Text("Binary file. Use Quick Look on the shelf.")
                        case .missing: Text("File unavailable")
                        case nil: DockLoadingIndicator()
                        }
                    }.task(id: url) {
                        let result = await ArtifactTextPreview.Content.load(
                            url, gatewayPath: record.value,
                            profileID: record.profileID, model: model)
                        if !Task.isCancelled { text = result }
                    }
                }
            } else {
                Text(record.value.hasPrefix("data:") ? "Inline preview unavailable" : record.value).textSelection(
                    .enabled)
            }
        }
    }
}
