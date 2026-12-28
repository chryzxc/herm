import Foundation
import Testing

@testable import Herm

struct ChatMediaSegmentTests {
    @Test func prefetchedMediaStillMatchesTheCurrentToolResults() async {
        let id = UUID()
        let text = "## Output\n\n![Diagram](/tmp/diagram.png)"
        let first = await Task.detached {
            ChatMediaSegment.prepared(messageID: id, revision: 1, text: text, activity: [])
        }.value
        let producer = ActiveToolCall(
            id: "image", name: "image_generate", input: "", context: "", startedAt: .now,
            result: "MEDIA:/tmp/extra.png", isComplete: true)
        #expect(first == [.markdown("## Output"), .media("/tmp/diagram.png")])
        #expect(ChatMediaSegment.prepared(messageID: id, revision: 1, text: text, activity: []) == first)
        #expect(
            ChatMediaSegment.prepared(messageID: id, revision: 1, text: text, activity: [producer])
                == first + [.media("/tmp/extra.png")])
        #expect(
            ChatMediaSegment.prepared(messageID: id, revision: 2, text: "Updated", activity: []) == [
                .markdown("Updated")
            ])
    }

    @Test func mixedReplyKeepsTheSurfaceAndEachDeliveryOnce() {
        let surface = """
            ~~~herm-ui
            {"version":1,"id":"summary","title":"Summary","fallback":"Finished","kind":"native","blocks":[{"type":"text","text":"Finished"}]}
            ~~~
            """
        let text = surface + "\n![Dog](/tmp/dog.jpg)\n::preview{file=\"/tmp/clip.mp4\"}"
        let segments = ChatMediaSegment.split(
            text, delivered: ["file:///tmp/dog.jpg", "/tmp/clip.mp4", "/tmp/report.pdf", "/tmp/report.pdf"])
        #expect(
            segments == [
                .markdown(surface), .media("/tmp/dog.jpg"), .media("/tmp/clip.mp4"), .media("/tmp/report.pdf"),
            ])
        guard case .markdown(let source)? = segments.first else { return }
        #expect(RichDocument(source).hasSurfaces)
    }

    @Test func anInlineWidgetIsNotAlsoShownAsAnAttachment() {
        let widget = "::preview{file=\"/tmp/widget.html\"}"
        #expect(
            ChatMediaSegment.split(widget, delivered: ["file:///tmp/widget.html", "/tmp/report.txt"])
                == [.markdown(widget), .media("/tmp/report.txt")])
    }

    @Test func userAttachmentsShowNamesAndPreserveMessageText() {
        let pending = UserMessageAttachments.split("[PDF: A report.pdf]\nCheck this")
        #expect(pending.names == ["A report.pdf"])
        #expect(pending.text == "Check this")
        let restored = UserMessageAttachments.split("Check this\n\n@file:`attachments/A report.pdf`")
        #expect(restored.names == ["A report.pdf"])
        #expect(restored.text == "Check this")
        let ordinary = UserMessageAttachments.split("Please read @file:notes.txt later")
        #expect(ordinary.names.isEmpty)
        #expect(ordinary.text == "Please read @file:notes.txt later")
        #expect(UserMessageAttachments.split("[document]\n\n@file:report.pdf").text.isEmpty)
        let paths = UserMessageAttachments.split("[File: report.pdf]\n@file:`/tmp/report.pdf`")
        #expect(paths.files.map(\.url) == [nil, URL(fileURLWithPath: "/tmp/report.pdf")])
        #expect(UserMessageAttachments.split("@file:relative/report.pdf").files.first?.url == nil)
        let local = URL(fileURLWithPath: "/tmp/pending.pdf")
        let pendingMessage = ChatMessage(role: .user, text: "[PDF: pending.pdf]", attachmentURLs: [local])
        #expect(pendingMessage.attachmentURLs == [local])
        #expect(pendingMessage.attachingImages([]).attachmentURLs == [local])
    }

    @Test @MainActor func restoredFileReferenceMatchesPendingAttachment() {
        let pending = ChatMessage(role: .user, text: "[PDF: report.pdf]\nCheck this")
        let restored = ChatMessage(role: .user, text: "Check this\n\n@file:attachments/report.pdf")
        #expect(DockModel.missingUserMessages([pending], from: [restored]).isEmpty)
        let other = ChatMessage(role: .user, text: "Check this\n\n@file:attachments/other.pdf")
        #expect(DockModel.missingUserMessages([pending], from: [other]).count == 1)
    }

    @Test @MainActor func openingAttachmentDiffKeepsItsOwnWorktree() {
        let center = FilePreviewCenter(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let files = [
            RepositoryFileChange(path: "src/main.swift", status: .modified, isStaged: true, renameSource: nil),
            RepositoryFileChange(path: "src/main.swift", status: .deleted, isStaged: false, renameSource: nil),
        ]
        center.openDiff(RepositoryAttachmentChanges(repositoryPath: "/tmp/other-worktree", files: files))
        #expect(center.attachmentDiff?.repositoryPath == "/tmp/other-worktree")
        #expect(center.attachmentDiff?.files == files)
    }

    @Test @MainActor func filePreviewOpensOneTabPerPathInItsSession() {
        let tabs = SessionMessageTabs()
        let report = URL(fileURLWithPath: "/tmp/report.md")
        tabs.open(.file(report), in: "a")
        tabs.open(.file(report), in: "a")
        tabs.open(.file(URL(fileURLWithPath: "/tmp/notes.md")), in: "a")
        #expect(tabs.workspace("a").tabs.map(\.content.title) == ["report.md", "notes.md"])
        #expect(tabs.workspace("b").tabs.isEmpty)
    }

    @Test func attachmentDiffUsesExactGitFileAndBothChangeScopes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        try git(["init"])
        let file = root.appendingPathComponent("FloatingChatOverlays.spec.js")
        try "original\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "."])
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "Initial"])
        #expect(await RepositoryService.attachmentChanges(url: file) == nil)
        try "staged\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "."])
        try "working\n".write(to: file, atomically: true, encoding: .utf8)
        let changes = try #require(await RepositoryService.attachmentChanges(url: file))
        #expect(changes.files.count == 2)
        for change in changes.files {
            let diff = try #require(await RepositoryService.diff(path: changes.repositoryPath, file: change))
            #expect(diff.text.contains(change.isStaged ? "+staged" : "+working"))
        }
        let newFile = root.appendingPathComponent("floating-dom-check.cjs")
        try "new code\n".write(to: newFile, atomically: true, encoding: .utf8)
        let added = try #require(await RepositoryService.attachmentChanges(url: newFile))
        #expect(added.files.first?.status == .untracked)
        let diff = await RepositoryService.diff(path: added.repositoryPath, file: added.files[0])
        #expect(diff?.text.contains("+new code") == true)
        #expect(await RepositoryService.attachmentChanges(url: root.appendingPathComponent("other.spec.js")) == nil)
        #expect(await RepositoryService.attachmentChanges(url: URL(string: "https://example.com/file.js")!) == nil)
        try FileManager.default.removeItem(at: file)
        #expect(await RepositoryService.attachmentChanges(url: file)?.files.contains { $0.status == .deleted } == true)
    }

    @Test func standaloneMarkdownImageBecomesMedia() {
        #expect(
            ChatMediaSegment.split("Here:\n![dog](/tmp/dog.png)\nDone") == [
                .markdown("Here:"), .media("/tmp/dog.png"), .markdown("Done"),
            ])
    }

    @Test func producerToolResultsDeliverFiles() {
        func call(_ name: String, _ result: String) -> ActiveToolCall {
            ActiveToolCall(
                id: name, name: name, input: "", context: "", startedAt: .now, result: result, isComplete: true)
        }
        #expect(
            ArtifactService.deliveredFiles(in: [
                call("image_generate", #"{"success": true, "image": "https://x.test/dog.png"}"#),
                call("text_to_speech", "MEDIA:/tmp/a.mp3"),
                call("read_file", #"{"path": "/tmp/src.swift"}"#),
            ]) == ["https://x.test/dog.png", "/tmp/a.mp3"])
    }

    @Test func splitsMediaLinesIntoAttachments() {
        let text = "The file is here:\nMEDIA:/Users/me/report.docx\nTap the attachment above to download it."
        #expect(
            ChatMediaSegment.split(text) == [
                .markdown("The file is here:"),
                .media("/Users/me/report.docx"),
                .markdown("Tap the attachment above to download it."),
            ])
    }

    @Test func splitsCRLFMediaLinesIntoAttachments() {
        let text = "Here:\r\nMEDIA:/fixture/Quarterly report.html\r\nDone"
        #expect(
            ChatMediaSegment.split(text) == [
                .markdown("Here:"), .media("/fixture/Quarterly report.html"), .markdown("Done"),
            ])
    }

    @Test func leavesInlineMentionsAndPlainTextAlone() {
        let text = "Use a `MEDIA:` tag like MEDIA:/tmp/x.png to deliver files."
        #expect(ChatMediaSegment.split(text) == [.markdown(text)])
        #expect(ChatMediaSegment.split("hello") == [.markdown("hello")])
    }

    @Test func keepsMediaExamplesInsideCodeFences() {
        let example = "~~~markdown\nMEDIA:/tmp/example.mp4\n![dog](/tmp/example.png)\n~~~"
        #expect(
            ChatMediaSegment.split(example + "\nMEDIA:/tmp/delivered.png")
                == [.markdown(example), .media("/tmp/delivered.png")])
    }

    @Test func stripsQuotesAroundPaths() {
        #expect(ChatMediaSegment.split("MEDIA: \"/tmp/a b.pdf\"") == [.media("/tmp/a b.pdf")])
    }

    @Test func standaloneUnquotedHTMLDeliveryUsesTheWholePath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = root.appendingPathComponent("Quarterly report.html")
        let contents = Data("<p>quarterly report</p>".utf8)
        try contents.write(to: report)
        let text = "Here is the report:\nMEDIA:\(report.path)\nDownload it above."

        let segments = ChatMediaSegment.split(text)
        #expect(segments == [.markdown("Here is the report:"), .media(report.path), .markdown("Download it above.")])
        let deliveries = segments.compactMap { segment -> String? in
            guard case .media(let path) = segment else { return nil }
            return path
        }
        let row = try #require(ConversationChangeSummary.merge(files: [], delivered: deliveries).first)
        let path = try #require(row.delivery)
        let source = try #require(ArtifactOpener.url(path))
        #expect(source.path == report.path)
        #expect(FileManager.default.fileExists(atPath: source.path))
        let saved = root.appendingPathComponent("saved.html")
        try FileManager.default.copyItem(at: source, to: saved)
        #expect(try Data(contentsOf: saved) == contents)
    }

    @Test func standaloneHTMLDeliveryKeepsExactPathAcrossConsumers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = root.appendingPathComponent("Quarterly report.html")
        let prefix = root.appendingPathComponent("Quarterly")
        try Data("decoy".utf8).write(to: prefix)
        let directive = "MEDIA:\(report.path)"
        let call = ActiveToolCall(
            id: "document", name: "document_create", input: "", context: "", startedAt: .now,
            result: directive, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [call]) == [report.path])
        let jsonCall = ActiveToolCall(
            id: "json", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"media_tag":"MEDIA:/fixture/Quarterly report.html"}"#, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [jsonCall]) == ["/fixture/Quarterly report.html"])
        let literalCall = ActiveToolCall(
            id: "literal", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"path":"/fixture/notes MEDIA: May.html"}"#, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [literalCall]) == ["/fixture/notes MEDIA: May.html"])
        let proseCall = ActiveToolCall(
            id: "prose", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"Saved: MEDIA:/fixture/demo.mp4 — ready"}"#, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [proseCall]) == ["/fixture/demo.mp4"])
        let pathPrefixedProse = ActiveToolCall(
            id: "path-prose", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"/fixture: Saved MEDIA:/fixture/demo.mp4 — ready"}"#, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [pathPrefixedProse]) == ["/fixture/demo.mp4"])
        let nestedCall = ActiveToolCall(
            id: "nested", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"/fixture: Saved MEDIA:/fixture/demo.mp4 — ready","files":["#
                + #"{"path":"/fixture/notes MEDIA:/fixture/other.mp4"}]}"#,
            isComplete: true)
        #expect(
            ArtifactService.deliveredFiles(in: [nestedCall])
                == ["/fixture/demo.mp4", "/fixture/notes MEDIA:/fixture/other.mp4"])
        let repeatedValue = ActiveToolCall(
            id: "repeated", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"/fixture/notes MEDIA:/fixture/demo.mp4", "#
                + #""path":"/fixture/notes MEDIA:/fixture/demo.mp4"}"#,
            isComplete: true)
        #expect(
            ArtifactService.deliveredFiles(in: [repeatedValue])
                == ["/fixture/demo.mp4", "/fixture/notes MEDIA:/fixture/demo.mp4"])
        let escapedCall = ActiveToolCall(
            id: "escaped", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"Saved: MEDIA:\"/fixture/a b.pdf\" — ready", "#
                + #""path":"\/fixture\/notes MEDIA: May.html"}"#,
            isComplete: true)
        #expect(
            ArtifactService.deliveredFiles(in: [escapedCall])
                == ["/fixture/a b.pdf", "/fixture/notes MEDIA: May.html"])
        let mixedCall = ActiveToolCall(
            id: "mixed", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"Saved: MEDIA:/fixture/demo.mp4 — ready","path":"/fixture/notes MEDIA: May.html"}"#,
            isComplete: true)
        #expect(
            Set(ArtifactService.deliveredFiles(in: [mixedCall])) == [
                "/fixture/demo.mp4", "/fixture/notes MEDIA: May.html",
            ])
        let session = HermesSession(
            id: "s1", title: "Report", preview: "", startedAt: nil, messageCount: 1, source: "hermes")
        let records = ArtifactService.extract(
            session: session, messages: [["role": "assistant", "content": directive]])
        #expect(records.contains { $0.value == report.path })
        let path = try #require(ArtifactService.deliveredFiles(in: [call]).first)
        let source = try #require(ArtifactOpener.url(path))
        #expect(source.path == report.path)
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test func mediaParsingKeepsLegacyTokenBoundaries() {
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/demo.mp4** see notes.html") == ["/fixture/demo.mp4"])
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/demo.m4v_ see notes.html") == ["/fixture/demo.m4v"])
        for ext in ["mp4", "m4v", "mov", "webm", "mkv", "avi"] {
            #expect(
                ArtifactService.mediaValues("MEDIA:/fixture/demo.\(ext), see notes.html")
                    == ["/fixture/demo.\(ext)"])
        }
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/demo.mp4, see notes.html") == ["/fixture/demo.mp4"])
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/demo.mp4 see notes.html") == ["/fixture/demo.mp4"])
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/demo.htm see notes.html") == ["/fixture/demo.htm"])
        #expect(
            ArtifactService.mediaValues("MEDIA:/fixture/report.html — details in notes.html")
                == ["/fixture/report.html"])
        #expect(ArtifactService.mediaValues("MEDIA:/tmp/a.html MEDIA:/tmp/b.html") == ["/tmp/a.html", "/tmp/b.html"])
        #expect(ArtifactService.mediaValues("See MEDIA:/tmp/a report.html") == ["/tmp/a"])
        #expect(ArtifactService.mediaValues("MEDIA:\"/tmp/a b.html\"") == ["/tmp/a b.html"])
        #expect(
            ArtifactService.mediaValues("MEDIA:/tmp/a report.HTM\nMEDIA:/tmp/b.pdf")
                == ["/tmp/a report.HTM", "/tmp/b.pdf"])
        #expect(ArtifactService.mediaValues("MEDIA:https://example.com/a.html") == ["https://example.com/a.html"])
        #expect(ArtifactService.mediaValues("MEDIA:/tmp/a report.pdf") == ["/tmp/a report.pdf"])
    }

    @Test func unquotedDeliveryPathsKeepTheirSpaces() {
        for path in [
            "/fixture/Action Log - 2026-12-24.xlsx", "~/My Files/The First Pulse.mp4", "/fixture/my backup.tar.gz",
            "/fixture/Report v1.2 (final).docx",
        ] {
            #expect(ChatMediaSegment.split("MEDIA:\(path)") == [.media(path)])
            #expect(ChatMediaSegment.split("`MEDIA:\(path)`") == [.media(path)])
            #expect(ArtifactService.mediaValues("MEDIA:\(path) — see notes.md") == [path])
        }
        #expect(ArtifactService.mediaValues("MEDIA:/fixture/Makefile") == ["/fixture/Makefile"])
    }

    @Test func markdownImagePathsDecodeEscapedSpaces() {
        #expect(ChatMediaSegment.split("![a](/tmp/a%20b.png)") == [.media("/tmp/a b.png")])
        #expect(
            ChatMediaSegment.split("![a](https://x.test/a%20b.png)") == [.media("https://x.test/a%20b.png")])
    }

    @Test func producerJSONKeepsDirectiveOrderBeforeLiteralPaths() {
        let call = ActiveToolCall(
            id: "ordered", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"output":"MEDIA:/fixture/z.mp4\nMEDIA:/fixture/Quarterly report.html\n"#
                + #"MEDIA:/fixture/d.mp4\nMEDIA:/fixture/q.mp4","path":"/fixture/b.mp4"}"#,
            isComplete: true)
        #expect(
            ArtifactService.deliveredFiles(in: [call]) == [
                "/fixture/z.mp4", "/fixture/Quarterly report.html", "/fixture/d.mp4", "/fixture/q.mp4",
                "/fixture/b.mp4",
            ])
    }

    @Test func producerJSONKeepsPathsInArrayOrder() {
        let call = ActiveToolCall(
            id: "paths", name: "document_create", input: "", context: "", startedAt: .now,
            result: #"{"artifacts":["/fixture/z.pdf","/fixture/a.pdf"]}"#, isComplete: true)
        #expect(ArtifactService.deliveredFiles(in: [call]) == ["/fixture/z.pdf", "/fixture/a.pdf"])
    }
}
