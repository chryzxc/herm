import SwiftUI
import UniformTypeIdentifiers

/// Hermes' inline widget contract (`::preview{file="path.html"}`): the agent writes an HTML file and the
/// reply frames it live, offline and sandboxed. Matches Hermes Desktop's sizing and `hermes.send` channel.
enum HermesInlinePreview {
    static let minHeight: CGFloat = 120
    static let maxHeight: CGFloat = 1200
    static let maxPromptLength = 500
    static let maxFileBytes = 2 * 1_048_576

    /// An HTML file path on the conversation's host, or nil for non-widget targets.
    static func htmlURL(_ file: String) -> URL? {
        guard file.hasPrefix("/") || file.hasPrefix("~/") || file.hasPrefix("file://"),
            let url = ArtifactOpener.url(file), url.isFileURL,
            url.host?.isEmpty != false,
            FilePreviewKind(url: url) == .html
        else { return nil }
        return url
    }

    nonisolated static func load(_ url: URL) -> String? {
        // A reused URL can cache the previous size across an atomic replacement.
        guard let revision = PlanFileRevision(url), revision.bytes <= maxFileBytes,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxFileBytes + 1),
            data.count == revision.bytes, !data.contains(0),
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { return nil }
        return text
    }

    @MainActor
    static func loadRemote(_ file: String, rpc: HermesControlRPC, profileID: String?) async -> String? {
        guard let url = htmlURL(file) else { return nil }
        let path = file.hasPrefix("file://") ? url.path : file
        guard let text = try? await rpc.gatewayTextFile(path: path, profileID: profileID), !text.isEmpty
        else { return nil }
        return await embedRemoteImages(text, file: path, rpc: rpc, profileID: profileID)
    }

    @MainActor
    static func embedRemoteImages(
        _ html: String, file: String, rpc: HermesControlRPC, profileID: String?
    ) async -> String {
        await embedImages(html, file: file) { try await rpc.gatewayFileData(path: $0, profileID: profileID) }
    }

    nonisolated static func readLocalImage(_ path: String) throws -> Data {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maxImageBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try Data(contentsOf: url)
    }

    static let maxImages = 12
    static let maxImageBytes = 8 * 1_048_576

    /// The frame is offline and cannot read files, so `<img>` files on the widget's own host are embedded.
    /// ponytail: static `<img src>` only; CSS `url()` and script-built images still need data URLs.
    static func embedImages(
        _ html: String, file: String, read: @Sendable (String) async throws -> Data
    ) async -> String {
        let folder = (file as NSString).deletingLastPathComponent
        let tag = #/(<img\b[^>]*?\ssrc\s*=\s*)(?:"([^"]*)"|'([^']*)')/#.ignoresCase()
        var embedded: [String: (url: String, size: Int)?] = [:]
        var remaining = maxImageBytes
        var output = ""
        var end = html.startIndex
        for match in html.matches(of: tag) {
            guard let source = match.output.2 ?? match.output.3,
                let image = imagePath(String(source), in: folder)
            else { continue }
            if embedded[image.path] == nil, embedded.count < maxImages {
                let data = try? await read(image.path)
                if let data, !data.isEmpty, data.count <= remaining {
                    embedded[image.path] = .some(
                        ("data:\(image.mime);base64,\(data.base64EncodedString())", data.count))
                } else {
                    embedded[image.path] = .some(nil)
                }
            }
            // Every use adds another copy to the page, so repeats spend the budget too.
            guard let value = embedded[image.path] ?? nil, value.size <= remaining else { continue }
            remaining -= value.size
            output += html[end..<match.range.lowerBound] + match.output.1 + "\"\(value.url)\""
            end = match.range.upperBound
        }
        return output + html[end...]
    }

    /// An image file named by an `src`, or nil for web, data and non-image sources.
    static func imagePath(_ source: String, in folder: String) -> (path: String, mime: String)? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&amp;", with: "&")
        let path: String
        if source.lowercased().hasPrefix("file:///") {
            guard let decoded = String(source.dropFirst(7)).removingPercentEncoding else { return nil }
            path = decoded
        } else if source.hasPrefix("//") || source.contains(#/^[A-Za-z][A-Za-z0-9+.\-]*:/#) {
            return nil
        } else {
            let decoded = source.removingPercentEncoding ?? source
            path =
                decoded.hasPrefix("/") || decoded.hasPrefix("~/")
                ? decoded : (folder as NSString).appendingPathComponent(decoded)
        }
        guard let mime = UTType(filenameExtension: (path as NSString).pathExtension)?.preferredMIMEType,
            mime.hasPrefix("image/")
        else { return nil }
        return (path, mime)
    }

    /// Hermes' frame defaults go first so the widget's own styles win; scripts run after its markup.
    static func document(_ html: String) -> String {
        let prelude = """
            <style>
            html,body{margin:0;padding:0;color:var(--foreground,inherit);}
            *{scrollbar-width:thin;scrollbar-color:var(--herm-secondary) transparent;}
            ::-webkit-scrollbar{width:8px;height:8px;background:transparent;}
            ::-webkit-scrollbar-thumb{border-radius:4px;background:var(--herm-secondary);}
            </style>
            """
        guard let close = html.range(of: "</body", options: [.caseInsensitive, .backwards]) else {
            return prelude + html + script
        }
        return prelude + html[..<close.lowerBound] + script + html[close.lowerBound...]
    }

    /// Reports content height and exposes `window.hermes.send` / `data-hermes-send`, acked by Herm.
    static let script = """
        <script>(function(){var last=0;function post(force){var b=document.body,d=document.documentElement;\
        var h=b?Math.max(b.scrollHeight,b.getBoundingClientRect().bottom+window.scrollY\
        +(parseFloat(getComputedStyle(b).marginBottom)||0)):(d?d.scrollHeight:0);\
        h=Math.ceil(h);if(force===true||Math.abs(h-last)>1){last=h;\
        parent.postMessage({type:'hermes-inline-preview-size',height:h},'*')}}\
        if(typeof ResizeObserver==='function'){var ro=new ResizeObserver(post);ro.observe(document.documentElement);\
        if(document.body)ro.observe(document.body)}addEventListener('load',function(){post(true)});post();\
        var n=0,w={};addEventListener('message',function(e){var d=e.data;\
        if(e.source!==parent||!d||d.type!=='hermes-inline-preview-intent-ack'||!w[d.id])return;\
        var r=w[d.id];delete w[d.id];r(d.ack)});\
        function send(p){if(typeof p!=='string'||!p.trim())return Promise.resolve({ok:false,error:'invalid'});\
        var id=++n;return new Promise(function(res){var k=setTimeout(function(){if(w[id]){delete w[id];\
        res({ok:false,error:'undelivered'})}},30000);w[id]=function(a){clearTimeout(k);res(a)};\
        parent.postMessage({type:'hermes-inline-preview-intent',id:id,prompt:p},'*')})}\
        window.hermes={send:send,maxLength:\(maxPromptLength)};\
        addEventListener('click',function(e){var el=e.target&&e.target.closest?e.target.closest('[data-hermes-send]'):null;\
        if(el){e.preventDefault();send(el.getAttribute('data-hermes-send')||'')}},true)})()</script>
        """
}

/// Host side of a widget frame: sizes it and turns accepted intents into a user turn in its session.
@MainActor
final class HermesPreviewBridge: GeneratedHTMLBridge {
    var send: (([String: Any]) -> Void)?
    var resize: ((CGFloat) -> Void)?
    var submit: ((String) async -> Bool)?
    var authorize: ((GeneratedHTMLActionApproval.Action) async -> Bool)?
    var destinationLabel = "Conversation"
    private var active = true
    private var pending = false
    var now: () -> Date = Date.init
    private var lastIntent: Date?

    func receive(_ message: [String: Any]) {
        guard active else { return }
        switch message["type"] as? String {
        case "hermes-inline-preview-size":
            if let height = (message["height"] as? NSNumber)?.doubleValue, height.isFinite, height > 0 {
                resize?(CGFloat(height))
            }
        case "hermes-inline-preview-intent":
            guard let id = message["id"] as? Int else { return }
            let prompt = (message["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if prompt.isEmpty { return ack(id, ["ok": false, "error": "invalid"]) }
            if prompt.count > HermesInlinePreview.maxPromptLength {
                return ack(id, ["ok": false, "error": "too_long", "maxLength": HermesInlinePreview.maxPromptLength])
            }
            if pending { return ack(id, ["ok": false, "error": "busy"]) }
            let time = now()
            if let lastIntent, time.timeIntervalSince(lastIntent) < 1 {
                let wait = Int(((1 - time.timeIntervalSince(lastIntent)) * 1000).rounded())
                return ack(id, ["ok": false, "error": "throttled", "retryAfterMs": wait])
            }
            lastIntent = time
            pending = true
            Task {
                defer { pending = false }
                let approved = await authorize?(.submitPrompt(prompt: prompt, conversation: destinationLabel)) ?? false
                guard active, !Task.isCancelled else { return }
                guard approved else { return ack(id, ["ok": false, "error": "cancelled"]) }
                let delivered = await submit?(prompt) ?? false
                ack(id, delivered ? ["ok": true] : ["ok": false, "error": "undelivered"])
            }
        default:
            break
        }
    }

    func invalidate() { active = false }

    private func ack(_ id: Int, _ ack: [String: Any]) {
        send?(["type": "hermes-inline-preview-intent-ack", "id": id, "ack": ack])
    }
}

struct HermesInlinePreviewView: View {
    let file: String
    @Environment(\.richReplyContext) private var context
    @Environment(\.chatSharesMacFiles) private var sharesMacFiles
    @Environment(\.chatGatewayFiles) private var gatewayFiles
    @State private var loadedRequest: [String]?
    @State private var html: String?
    @State private var contentHeight: CGFloat = 280
    @StateObject private var state = GeneratedHTMLLoadState()

    var body: some View {
        let request = [context?.sourceKey ?? "", file]
        let height = min(max(contentHeight, HermesInlinePreview.minHeight), HermesInlinePreview.maxHeight)
        if let url = HermesInlinePreview.htmlURL(file) {
            Group {
                if loadedRequest == request, let html, state.error == nil {
                    GeneratedHTMLWebView(
                        html: html, state: state, bridge: bridge(),
                        passesScroll: contentHeight <= HermesInlinePreview.maxHeight
                    )
                    .id(request + [String(DockThemeRuntime.revision)])
                    .frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous))
                    .accessibilityLabel(url.lastPathComponent)
                } else if loadedRequest == request {
                    if !(context?.model?.sharesMacWorkspace ?? sharesMacFiles) {
                        Text("Inline preview unavailable").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    }
                    ChatMediaAttachmentCard(path: file)
                } else {
                    Color.clear.frame(height: height)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: request) {
                state.error = nil
                let result = await load(url)
                guard !Task.isCancelled else { return }
                html = result.map(HermesInlinePreview.document)
                loadedRequest = request
            }
        } else {
            ChatMediaAttachmentCard(path: file)
        }
    }

    private func load(_ url: URL) async -> String? {
        if context?.model?.sharesMacWorkspace ?? sharesMacFiles {
            return await Task.detached(priority: .utility) {
                guard let html = HermesInlinePreview.load(url) else { return nil }
                return await HermesInlinePreview.embedImages(html, file: url.path) {
                    try HermesInlinePreview.readLocalImage($0)
                }
            }.value
        }
        if let context, let model = context.model {
            return await HermesInlinePreview.loadRemote(
                file, rpc: HermesControlRPC(client: model.controlRPCClient), profileID: context.destination.profileID)
        }
        // Rooms have no session context; the member's gateway file still renders.
        guard let remote = gatewayFiles?.file(file) else { return nil }
        return await HermesInlinePreview.loadRemote(
            file, rpc: HermesControlRPC(client: remote.client), profileID: remote.profileID)
    }

    private func bridge() -> HermesPreviewBridge {
        let bridge = HermesPreviewBridge()
        bridge.resize = { contentHeight = $0 }
        let context = context
        bridge.destinationLabel = context?.destination.title ?? "Conversation"
        bridge.submit = { prompt in
            guard let context, context.isCurrent, let model = context.model else { return false }
            var record = QuickDraftRecord(destination: context.destination, text: prompt)
            record.requestsVisualReply = false
            return (try? await model.submitQuickDraft(record) { _ in }) != nil
        }
        return bridge
    }
}
