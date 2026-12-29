import SwiftUI
import UniformTypeIdentifiers

/// File types Herm previews in-app. Anything not mapped here opens in its
/// default app; add a case (and its pane branch) to support a new type.
enum FilePreviewKind {
    case markdown, html, text, image, pdf, quickLook

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    private static let textExtensions: Set<String> = [
        "txt", "log", "json", "yaml", "yml", "toml", "csv", "xml", "css", "js", "ts", "tsx", "jsx",
        "swift", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cpp", "sh", "zsh", "sql", "ini", "env",
    ]

    var hasSourceToggle: Bool { self == .html || self == .markdown }
    var usesNativeViewer: Bool { self == .image || self == .pdf || self == .quickLook }

    init?(url: URL) {
        if !url.isFileURL {
            if url.absoluteString.hasPrefix("data:image/") {
                guard url.absoluteString.count <= RichDocument.maximumBytes else { return nil }
                self = .image
                return
            }
            guard RichResourcePolicy.url(url.absoluteString, image: true) == url,
                ArtifactService.kind(for: url.path) == .image
            else { return nil }
            self = .image
            return
        }
        self.init(path: url.path)
    }

    init?(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        if Self.markdownExtensions.contains(ext) {
            self = .markdown
        } else if ["html", "htm", "xhtml"].contains(ext) {
            self = .html
        } else if Self.textExtensions.contains(ext) {
            self = .text
        } else if ext == "pdf" {
            self = .pdf
        } else if [
            "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "rtfd", "odt", "ods", "odp",
        ].contains(ext)
            || type?.conforms(to: .audiovisualContent) == true
        {
            self = .quickLook
        } else if type?.conforms(to: .plainText) == true
            || type?.conforms(to: .sourceCode) == true
        {
            self = .text
        } else if ArtifactService.kind(for: path) == .image || type?.conforms(to: .image) == true {
            self = .image
        } else {
            return nil
        }
    }
}

/// Keep the source view owned by its host (editor, review, or gateway).
struct FileDocumentPreview<Source: View>: View {
    let kind: FilePreviewKind?
    let text: String
    /// Rendered in place of `text` when a host embedded the page's images.
    var html: String? = nil
    @Binding var showsSource: Bool
    var sourceOnly = false
    var tools: AnyView? = nil
    @ViewBuilder let source: () -> Source

    var body: some View {
        if !sourceOnly && kind?.hasSourceToggle == true {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    DockTabButton(title: "Preview", icon: .eye, isSelected: !showsSource, height: 28) {
                        showsSource = false
                    }
                    DockTabButton(title: "Source", icon: .fileText, isSelected: showsSource, height: 28) {
                        showsSource = true
                    }
                    Spacer(minLength: 0)
                    tools
                }
                .dockPadding(.horizontal, 8)
                .frame(height: ToolsTopFade.reserved)
                if showsSource {
                    source()
                } else if kind == .html {
                    FileHTMLPreview(html: html ?? text).id(text)
                } else {
                    ReportPreview(text: text)
                }
            }
        } else {
            source()
        }
    }
}

private struct ReportPreview: View {
    let text: String
    @State private var outline = false
    @State private var sections: [ReportSection] = []

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                if !sections.isEmpty {
                    Button("Outline") { outline = true }.buttonStyle(.dockSecondary)
                        .dockPopover(isPresented: $outline, arrowEdge: .bottom) {
                            ScrollView {
                                LazyVStack(alignment: .leading) {
                                    ForEach(sections) { section in
                                        if let title = section.title {
                                            Button("\(section.id + 1). \(title)") {
                                                outline = false
                                                proxy.scrollTo(section.id, anchor: .top)
                                            }.buttonStyle(.dockLink)
                                        }
                                    }
                                }.dockPadding(12)
                            }.frame(width: 300, height: 320).dockMenuSurface()
                        }
                }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        if sections.isEmpty { MarkdownMessageView(markdown: text) }
                        ForEach(sections) { section in MarkdownMessageView(markdown: section.body).id(section.id) }
                    }.frame(maxWidth: .infinity, alignment: .leading).dockPadding(DockSpacing.inspectorInset)
                }
            }
        }
        .task(id: text) {
            sections = []
            guard text.utf8.count >= 1500 else { return }
            let parsed = await Task.detached(priority: .utility) { [text] in ReportSection.split(text) }.value
            if !Task.isCancelled, parsed.compactMap(\.title).count > 1 { sections = parsed }
        }
    }
}

private struct FileHTMLPreview: View {
    let html: String
    @StateObject private var state = GeneratedHTMLLoadState()

    var body: some View {
        if let error = state.error {
            DockEmptyState(title: "HTML preview unavailable", detail: error, icon: .warning)
        } else {
            // No shared widget identity, host bridge, file URL, or app theme.
            GeneratedHTMLWebView(html: html, state: state, usesDocumentStyles: true)
                .overlay {
                    if state.loading { DockLoadingIndicator().allowsHitTesting(false) }
                }
        }
    }
}

extension ArtifactRecord {
    var inspectorFileURL: URL? {
        guard generated == nil, unavailableBookmark == nil, kind == .file || kind == .image,
            let url = ArtifactOpener.url(value), url.isFileURL
        else { return nil }
        return url
    }
}

/// Resolve the owning host before creating any file-backed view.
struct InspectorFilePreview: View {
    let url: URL
    let model: DockModel
    var artifact: ArtifactRecord? = nil

    var body: some View {
        if url.isFileURL && !model.sharesMacWorkspace {
            let path = artifact.map { $0.value.hasPrefix("file://") ? url.path : $0.value } ?? url.path
            let profile = artifact?.profileID ?? model.sessionProfileID
            GatewayFilePreviewView(client: model.controlRPCClient, path: path, profileID: profile)
                .id([profile, path])
                .id(ObjectIdentifier(model.controlRPCClient))
        } else {
            FilePreviewPane(url: url, model: model).id(url)
        }
    }
}
