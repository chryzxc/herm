import AppKit
import SwiftUI
import Testing
import WebKit

@testable import Herm

@MainActor
struct GenerativeUIIsolationTests {
    private let surface = """
        ```herm-ui
        {"version":1,"id":"example","title":"Example","fallback":"Readable result","kind":"html","html":"<script>throw new Error('must not run')</script>"}
        ```
        """

    @Test func writtenReplyMountsItsInlineWidget() async throws {
        let key = GenerativeUIIntegration.preferenceKey
        let preference = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(preference, forKey: key) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try "<p>Job listings</p>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let host = NSHostingView(
            rootView: GenerativeUIIntegration.renderReply("Here’s the table.\n\n::preview{file=\"\(file.path)\"}")
                .environment(\.chatSharesMacFiles, true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func hasWebView(_ view: NSView) -> Bool {
            view is WKWebView || view.subviews.contains { hasWebView($0) }
        }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if hasWebView(host) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("The completed written reply did not mount the inline HTML widget.")
    }

    @Test func writtenRepliesPreserveCardsWidgetsAndDiagramsTogether() throws {
        let diagram = "```mermaid\ngraph TD; A-->B\n```"
        let directive = #"::preview{file="/home/hermes/cache/job-listings.html"}"#
        let text = "Here’s the table.\n" + surface + "\n" + directive + "\n" + diagram
        let document = RichDocument(text)
        try #require(document.segments.count == 4)
        #expect(document.segments[0] == .markdown("Here’s the table."))
        guard case .surface(let card, _) = document.segments[1] else {
            Issue.record("The generated card was lost beside a widget.")
            return
        }
        #expect(card.kind == .html)
        #expect(document.segments[2] == .preview("/home/hermes/cache/job-listings.html"))
        #expect(document.segments[3] == .diagram("graph TD; A-->B"))
        #expect(!RichDocument(text, streaming: true).segments.contains(document.segments[2]))
        #expect(!RichDocument("```\n" + directive + "\n```").hasSurfaces)
    }

    @Test func surfaceMarkerIsFoundAfterNonASCIIText() {
        #expect(RichDocument.mentionsSurface("é 👋\n" + surface))
        #expect(!RichDocument.mentionsSurface(""))
        #expect(!RichDocument.mentionsSurface("herm-u"))
        #expect(!RichDocument.mentionsSurface(String(repeating: "é plain reply ", count: 1_000)))
    }

    @Test func promptRemainsSelfContainedWithoutTheOptionalReferencePlugin() {
        let context = RichGenerationContext(
            profileID: "p", sessionID: "s", availableRecords: [.trace],
            recordReferences: [.init(kind: .trace, id: "s")])
        let prompt = GenerativeUIIntegration.preparePrompt(
            "Explain this", enabled: true, context: context, servedByPlugin: false)
        #expect(prompt.contains("Envelope:"))
        #expect(prompt.contains("record.trace (v2)"))
        #expect(!prompt.contains("call herm_reference"))
        #expect(GenerativeUIIntegration.displayUserText(prompt) == "Explain this")
    }

    @Test func explicitArtifactUsesPluginCatalog() throws {
        let request = "What changed in the release?"
        let prepared = GenerativeUIIntegration.preparePrompt(request, enabled: true, servedByPlugin: true)
        #expect(prepared.contains("This turn explicitly requests a Herm artifact."))
        #expect(prepared.contains("Honor explicit requests for plain text, raw code, or another exact format."))
        #expect(prepared.contains("herm_reference"))
        #expect(!prepared.contains("Available blocks:"))
        let examples = prepared.split(separator: "\n").filter {
            $0.hasPrefix("Short answer: ") || $0.hasPrefix("Native table: ")
        }
        #expect(examples.count == 2)
        for line in examples {
            let example = try #require(line.split(separator: ":", maxSplits: 1).last)
            let surface = try JSONDecoder().decode(RichSurface.self, from: Data(example.utf8))
            #expect(surface.validate())
        }
        #expect(GenerativeUIIntegration.displayUserText(prepared) == request)
        #expect(GenerativeUIIntegration.preparePrompt(prepared, enabled: true, servedByPlugin: true) == prepared)
        #expect(GenerativeUIIntegration.preparePrompt(prepared, enabled: false, servedByPlugin: true) == request)
    }

    @Test func preferenceDefaultsOnAndChangesImmediately() {
        let key = GenerativeUIIntegration.preferenceKey
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        let request = """
            Create a savings calculator with starting balance, monthly contribution, annual interest rate, and years.
            """
        UserDefaults.standard.removeObject(forKey: key)
        #expect(GenerativeUIIntegration.isEnabled)
        let prepared = GenerativeUIIntegration.preparePrompt(request)
        #expect(prepared.hasPrefix(request))
        #expect(prepared.contains("This turn explicitly requests a Herm artifact."))
        #expect(prepared.contains("return a working self-contained HTML surface"))
        #expect(prepared.contains("Wire inputs to update results immediately."))
        #expect(prepared.contains("Honor explicit requests for plain text, raw code, or another exact format."))
        #expect(GenerativeUIIntegration.displayUserText(prepared) == request)
        #expect(GenerativeUIIntegration.preparePrompt(prepared) == prepared)
        UserDefaults.standard.set(false, forKey: key)
        #expect(!GenerativeUIIntegration.isEnabled)
        #expect(GenerativeUIIntegration.preparePrompt(request) == request)
        UserDefaults.standard.set(true, forKey: key)
        #expect(GenerativeUIIntegration.preparePrompt(request) == prepared)
    }

    @Test func sessionRulesGuideStructuredRepliesAndPreserveSpokenInstructions() throws {
        let rules = RichFeatureRegistry.rules
        #expect(rules.contains("Use ordinary Markdown for simple written answers."))
        #expect(rules.contains("charts for trends"))
        #expect(rules.contains("herm_reference"))
        let name = "WrittenRules-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let allRules = HermAgentSurfaces.current(defaults: defaults).map(\.rules).joined(separator: "\n\n")
        #expect(allRules.contains(rules))
        #expect(allRules.count <= HermAgentSurfaces.ruleBudget)
        #expect(!rules.contains("for every answer"))
        #expect(rules.contains("For spoken turns, follow that turn's instructions"))
    }

    @Test func legacyInstructionBlocksAreHiddenFromDisplayedPrompts() {
        let rendering = "\n\n[Herm rendering context v1]\nUse herm-ui.\n[/Herm rendering context]"
        let simulator = "\n\n<herm-simulator-preference>\nHerm setting — ON.\n</herm-simulator-preference>"
        #expect(GenerativeUIIntegration.displayUserText("Run it" + rendering + simulator) == "Run it")
        #expect(GenerativeUIIntegration.displayUserText("Run it" + simulator) == "Run it")
        #expect(GenerativeUIIntegration.displayUserText("Run it" + rendering) == "Run it")
        #expect(
            GenerativeUIIntegration.displayUserText("Mentions </herm-simulator-preference>")
                == "Mentions </herm-simulator-preference>")
    }

    @Test func normalBuildIncludesVisualsWithReadableDisabledFallback() {
        #expect(GenerativeUIIntegration.isCompiledIn)
        #expect(GenerativeUIIntegration.preparePrompt("Request", enabled: false) == "Request")
        #expect(GenerativeUIIntegration.preparePrompt("Request", enabled: true).contains("Herm rendering context"))
        #expect(GenerativeUIIntegration.plainText(surface, enabled: false).contains("Readable result"))
        #expect(!GenerativeUIIntegration.plainText(surface, enabled: false).contains("<script>"))
    }

    @Test func presentationDoesNotRewriteCanonicalMessagesOrToolArchives() throws {
        let original = ChatMessage(role: .hermes, text: surface)
        #expect(original.text == surface)
        #expect(original.attachingImages([]).text == surface)
        // Optional metadata written by an older experiment remains safely ignorable.
        let old = Data(
            #"{"id":"old","name":"terminal","input":"","context":"","startedAt":0,"isComplete":true,"facts":{"outcome":"failed"}}"#
                .utf8)
        let call = try JSONDecoder().decode(ActiveToolCall.self, from: old)
        let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(call)) as? [String: Any])
        #expect(call.id == "old" && call.isComplete)
        #expect(saved["facts"] == nil)
    }

    @Test func oldRenderingContextIsHiddenOnlyInPresentation() {
        let stored = "Question\n\n[Herm rendering context v1]\nOld catalog\n[/Herm rendering context]"
        let message = ChatMessage(role: .user, text: stored)
        #expect(message.text == stored)
        #expect(GenerativeUIIntegration.readableText(message) == "Question")
        #expect(
            GenerativeUIIntegration.displayUserText("Ordinary [Herm rendering context v1] text")
                == "Ordinary [Herm rendering context v1] text")
    }

    @Test func ordinaryStreamingDoesNotRestartRichParsingAndRichRequestsInvalidate() throws {
        var text = "# Ordinary Markdown\n\n"
        for _ in 0..<100 {
            text += "Another **streaming** chunk.\n"
            #expect(RichDocumentParseRequest(text, streaming: true, identity: "session/message:1") == nil)
        }
        #expect(RichDocumentParseRequest(text, streaming: false, identity: "session/message:1") == nil)
        let live = try #require(RichDocumentParseRequest(surface, streaming: true, identity: "session/message:1"))
        let completed = try #require(RichDocumentParseRequest(surface, streaming: false, identity: "session/message:1"))
        #expect(live != completed)
        #expect(
            completed
                != RichDocumentParseRequest(surface + "\nNew content", streaming: false, identity: completed.identity))
        #expect(completed != RichDocumentParseRequest(surface, streaming: false, identity: "another-session/message:1"))
        #expect(completed != RichDocumentParseRequest(surface, streaming: false, identity: "session/message:2"))
        #expect(RichDocument(live.source, streaming: live.streaming).segments == [.pending])
        #expect(RichDocument(completed.source, streaming: completed.streaming).plainText.contains("Readable result"))
    }

    @Test func streamingPresentationSurvivesAppendOnlyParsingWithoutReusingOtherReplies() throws {
        let source = "Intro\n\n```herm-ui\n{"
        let pending = try #require(RichDocumentParseRequest(source, streaming: true, identity: "session/message"))
        for suffix in ["\"version\":1", "\"version\":1,\"title\":\"Longer content"] {
            let next = try #require(
                RichDocumentParseRequest(source + suffix, streaming: true, identity: pending.identity))
            #expect(pending.canPresent(whileParsing: next))
            #expect(
                RichDocument(source, streaming: true).segments == RichDocument(next.source, streaming: true).segments)
        }
        let finished = try #require(RichDocumentParseRequest(source, streaming: false, identity: pending.identity))
        #expect(pending.canPresent(whileParsing: finished))
        #expect(!finished.canPresent(whileParsing: pending))
        let replacement = try #require(
            RichDocumentParseRequest("```herm-ui\n{}", streaming: true, identity: pending.identity))
        #expect(!pending.canPresent(whileParsing: replacement))
        let other = try #require(RichDocumentParseRequest(source, streaming: true, identity: "other/message"))
        #expect(!pending.canPresent(whileParsing: other))
        #expect(RichDocument.preparing.segments == [.pending])
    }

    @Test func closedVisualsDoNotWaitForProseButInteractiveContentStillDoes() async throws {
        let diagram = "```mermaid\ngraph TD; A-->B\n```"
        let chart = """
            ```herm-ui
            {"version":1,"id":"chart","title":"Comparison","fallback":"One and two","kind":"native",
            "blocks":[{"type":"chart","style":"bar","points":[{"label":"A","value":1},{"label":"B","value":2}]}]}
            ```
            """
        let prose = "The rest of the explanation is still streaming."
        let open = String(chart.dropLast(3))
        #expect(RichDocument(open, streaming: true).segments == [.pending])
        let liveText = chart + "\n" + surface + "\n" + diagram + "\n" + prose
        let cache = RichDocumentCache()
        let live = await cache.document(liveText, streaming: true)
        #expect(live.segments.count == 4)
        #expect(live.segments[0].showsInVoiceGlance)
        #expect(live.segments[1] == .pending)
        #expect(live.segments[2] == .diagram("graph TD; A-->B"))
        #expect(live.segments[3] == .markdown(prose))

        let final = await cache.document(liveText, streaming: false)
        #expect(final.segments[0] == live.segments[0])
        guard case .surface(let artifact, _) = final.segments[1] else {
            Issue.record("Closed HTML did not become available after the reply completed.")
            return
        }
        #expect(artifact.kind == .html)
    }

    @Test func pendingReplyKeepsItsHeightBetweenStreamingChunks() async throws {
        func reply(_ text: String) -> some View {
            GenerativeUIIntegration.renderReply(text, streaming: true, enabled: true) {
                Text("Ordinary reply")
            }.frame(width: 320, alignment: .leading)
        }
        var source = "Explanation before the interactive view.\n\n```herm-ui\n{"
        let host = NSHostingView(rootView: reply(source))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        // The prose appears after an async parse; under parallel test load that outlasts a fixed sleep.
        for _ in 0..<100 where host.fittingSize.height <= 44 {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        let height = host.fittingSize.height
        #expect(height > 44)
        for chunk in ["\"version\":1,", "\"title\":\"Interactive", " view\",", "\"html\":\"<main>"] {
            source += chunk
            host.rootView = reply(source)
            host.layoutSubtreeIfNeeded()
            #expect(abs(host.fittingSize.height - height) < 1)
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            #expect(abs(host.fittingSize.height - height) < 1)
        }
    }

    @Test func defaultChatRendererReturnsToTheOrdinaryFallbackAfterRichContent() async throws {
        var appearances = 0
        var disappearances = 0
        func reply(_ text: String, streaming: Bool) -> some View {
            GenerativeUIIntegration.renderReply(text, streaming: streaming) {
                Text("Existing renderer")
                    .onAppear { appearances += 1 }
                    .onDisappear { disappearances += 1 }
            }
        }
        let host = NSHostingView(rootView: reply("Plain reply", streaming: true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(appearances == 1)
        for index in 0..<5 {
            host.rootView = reply("Plain reply, chunk \(index)", streaming: true)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(appearances == 1)
        #expect(disappearances == 0)
        host.rootView = reply(surface, streaming: true)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(disappearances == 1)
        host.rootView = reply(surface, streaming: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(appearances == 1)
        host.rootView = reply("Next ordinary reply", streaming: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(appearances == 2)
    }

    @Test func disabledRendererUsesExistingContent() async throws {
        var appeared = false
        let root = GenerativeUIIntegration.renderReply("Plain reply", enabled: false) {
            Text("Existing conversation renderer").onAppear { appeared = true }
        }
        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(appeared)
    }
}
