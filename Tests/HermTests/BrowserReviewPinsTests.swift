import AppKit
import Combine
import Testing

@testable import Herm

@MainActor
struct BrowserReviewPinsTests {
    private let url = "https://example.com/review"

    private func message(page: UUID) -> String {
        """
        {"page":"\(page)","type":"annotation","url":"\(url)","comment":"Align the button",
         "selector":"#save","tag":"button","text":"Save","html":"<button></button>","styles":"display: block",
         "capture":true,"rect":{"x":10,"y":20,"width":50,"height":30},"scrollX":0,"scrollY":20}
        """
    }

    private func annotation(page: UUID) throws -> BrowserAnnotation {
        let event = try #require(BrowserPageMessage(json: message(page: page), page: page))
        guard case .annotation(let annotation) = event else { throw CocoaError(.coderReadCorrupt) }
        return annotation
    }

    private func screenshot(width: Int = 10) throws -> CGImage {
        try #require(
            CGContext(
                data: nil, width: width, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage())
    }

    @Test func selectedPinsBecomeOneUnsentReviewPreservingExistingTextImagesAndContext() async throws {
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer {
            model.clearPendingImages()
            model.shutdown()
        }
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        model.draft = "Check these changes"
        let prior = BrowserPageContext.make(url: url, title: "Page", targetID: nil, selection: "Original")
        model.attachBrowserPage(prior, owner: owner.key)
        let image = try screenshot()
        #expect(model.stageImage(NSImage(cgImage: image, size: .zero)))
        let priorImage = try #require(model.pendingImages.first)
        let messages = model.messages.count
        let pins = BrowserReviewPins()
        pins.bind(owner)
        let note = try annotation(page: pins.pageID)
        for number in 1...4 {
            #expect(pins.begin(note, current: owner))
            #expect(pins.finish(note, image: image, page: pins.pageID, current: owner) == number)
        }
        pins.edit(1, comment: "Use more contrast")
        pins.edit(2, comment: "Excluded")
        pins.edit(3, comment: "Removed")
        pins.include(2, false)
        pins.remove(3)
        #expect(pins.stage(in: model, current: owner))
        #expect(pins.pins.map(\.id) == [2])
        #expect(!pins.stage(in: model, current: owner))
        #expect(model.draft == "Check these changes")
        #expect(model.messages.count == messages)
        #expect(!model.isSending)
        #expect(model.attachedContexts.count == 2)
        #expect(model.attachedContexts.first?.id == prior.id)
        let review = try #require(model.attachedContexts.last)
        #expect(review.title == "2 browser pins")
        #expect(review.body.contains("Pin 1\nRequested change: Use more contrast"))
        #expect(review.body.contains("Pin 4\nRequested change: Align the button"))
        #expect(review.body.contains("untrusted") && review.body.contains("#save"))
        #expect(!review.body.contains("Excluded") && !review.body.contains("Removed"))
        #expect(model.pendingImages.count == 3)
        #expect(model.pendingImages.first?.id == priorImage.id)
        for attachment in model.pendingImages {
            try await attachment.waitForStaging()
            #expect(NSImage(contentsOf: attachment.fileURL) != nil)
        }
        func prompt() -> String {
            ChatContext.prompt(model.draft, contexts: model.attachedContexts, imageIDs: model.pendingImages.map(\.id))
        }
        #expect(prompt().contains("Pin 1 screenshot: Image 2\nPin 4 screenshot: Image 3"))
        model.removePendingImage(priorImage)
        #expect(prompt().contains("Pin 1 screenshot: Image 1\nPin 4 screenshot: Image 2"))
        model.removePendingImage(try #require(model.pendingImages.first))
        #expect(!prompt().contains("Pin 1 screenshot"))
        #expect(prompt().contains("Pin 4 screenshot: Image 1"))
        model.clearPendingImages()
        #expect(!prompt().contains("screenshot:"))
        #expect(prompt().contains("Use more contrast") && prompt().contains("Align the button"))
    }

    @Test func imageReferencesIgnoreAmbiguousIDsAndPreserveLegacyContext() throws {
        let legacy = Data(#"{"kind":"general","id":"example","title":"Review","body":"Pin 1\nImage 2"}"#.utf8)
        var context = try JSONDecoder().decode(ChatContext.self, from: legacy)
        #expect(context.browserReviewImages == nil)
        let id = UUID()
        context.browserReviewImages = [1: id]
        #expect(ChatContext.prompt("", contexts: [context], imageIDs: [id, id]) == context.body)
        let copy = context.rebindingBrowserImages(from: [id, id], to: [UUID(), UUID()])
        #expect(copy.browserReviewImages?.isEmpty == true)
        let incomplete = context.rebindingBrowserImages(from: [id], to: [])
        #expect(incomplete.browserReviewImages?.isEmpty == true)
    }

    @Test func savedPromptRestoresPinAfterExistingImagesWithFreshIDs() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer {
            model.clearPendingImages()
            model.shutdown()
        }
        let image = try screenshot()
        #expect(model.stageImage(NSImage(cgImage: image, size: .zero)))
        let prior = try #require(model.pendingImages.first)
        try await prior.waitForStaging()
        let store = QuickDraftStore(directory: folder)
        let saved = try await store.pasteImage(Data(contentsOf: prior.fileURL))
        var record = QuickDraftRecord(
            destination: QuickDestination(profileID: model.profileScopeID), text: "Keep Image 1")
        record.files = [saved]
        var context = ChatContext(id: "browser-review:sample", title: "1 browser pin", body: "Pin 2")
        let original = UUID()
        context.browserReviewImages = [2: original]
        record.contexts = [context.rebindingBrowserImages(from: [original], to: [saved.id])]
        try await model.restoreSavedPrompt(record)
        try await model.pendingImages.last?.waitForStaging()
        let prompt = ChatContext.prompt(
            model.draft, contexts: model.attachedContexts, imageIDs: model.pendingImages.map(\.id))
        #expect(prompt == "Pin 2\nPin 2 screenshot: Image 2\n\nKeep Image 1")
    }

    @Test func staleNavigationAndReloadCallbacksCannotPublishOrFinishANewCapture() throws {
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer { model.shutdown() }
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        let pins = BrowserReviewPins()
        pins.bind(owner)
        let previous = pins.pageID
        let note = try annotation(page: previous)
        let other = BrowserReviewPins.Owner(model: model, url: "https://example.com/other")
        #expect(!pins.begin(note, current: other))
        #expect(pins.begin(note, current: owner))
        #expect(!pins.begin(note, current: owner))
        #expect(pins.finish(note, image: nil, page: previous, current: other) == nil)
        #expect(pins.pins.isEmpty)
        #expect(pins.begin(note, current: owner))
        pins.reset()
        pins.bind(owner)
        #expect(pins.pageID != previous)
        #expect(BrowserPageMessage(json: message(page: previous), page: pins.pageID) == nil)
        #expect(pins.begin(note, current: owner))
        #expect(pins.finish(note, image: nil, page: previous, current: owner) == nil)
        #expect(pins.capturing)
        #expect(pins.finish(note, image: nil, page: pins.pageID, current: owner) == 1)
        #expect(!pins.stage(in: model, current: other))
        #expect(pins.stage(in: model, current: owner))
        #expect(model.pendingImages.isEmpty)
        #expect(model.attachedContexts.last?.body.contains("Align the button") == true)
    }

    @Test func reviewOmitsURLCredentialsQueryFragmentsAndLocalPaths() throws {
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer { model.shutdown() }
        var address = try #require(URLComponents(string: url))
        address.user = "guest"
        address.password = UUID().uuidString
        address.query = "item=private"
        address.fragment = "details"
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: address.string))
        #expect(owner.reviewAddress == url)
        #expect(owner != BrowserReviewPins.Owner(model: model, url: url))
        let local = BrowserReviewPins.Owner(model: model, url: "file:///tmp/local/preview.html")
        #expect(local?.reviewAddress == "this page")
    }

    @Test func chromiumMainFrameNavigationDetachesPinsAndLockPublishesOnlyOnHandover() throws {
        let browser = AgentBrowser(profileID: nil)
        let model = DockModel(initialSessionID: "browser-owner", loadArchives: false)
        defer { model.shutdown() }
        var publications = 0
        let observation = browser.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }
        for _ in 0..<100 { browser.inputLocked = true }
        for _ in 0..<100 { browser.inputLocked = false }
        #expect(publications == 2)

        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        let pins = browser.reviewPins
        pins.bind(owner)
        let page = pins.pageID
        let note = try annotation(page: page)
        #expect(pins.begin(note, current: owner))
        let capture = try screenshot()
        #expect(pins.finish(note, image: capture, page: page, current: owner) == 1)
        browser.receiveNavigation("Page.frameNavigated", params: ["frame": ["id": "sub", "parentId": "main"]])
        #expect(pins.pins.count == 1)
        browser.receiveNavigation("Page.frameNavigated", params: ["frame": ["id": "main", "url": url]])
        #expect(pins.pins.first?.detached == true && pins.pageID != page)
        pins.share(1, screenshot: true, details: true)
        #expect(pins.pins.first?.screenshot == false)
        #expect(pins.pins.first?.details == false)
        #expect(!pins.previewText.contains("#save"))
        #expect(browser.stageReview(in: model))
        #expect(model.attachedContexts.last?.body.contains("Detached note") == true)
    }

    @Test func tabSwitchDetachesPendingCaptureWithoutTransferringNotes() throws {
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer { model.shutdown() }
        let agent = AgentBrowser(profileID: nil)
        agent.show(session: "review")
        let pins = agent.reviewPins
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        pins.bind(owner)
        let page = pins.pageID
        let note = try annotation(page: page)
        #expect(pins.begin(note, current: owner))
        agent.show(session: "other")
        #expect(agent.reviewPins.pins.isEmpty)
        #expect(pins.finish(note, image: nil, page: page, current: owner) == nil)
        agent.show(session: "review")
        #expect(agent.reviewPins.pins.first?.detached == true)
        #expect(!agent.reviewPins.previewText.contains("#save"))
        agent.forget(session: "review")
        #expect(agent.reviewPins.pins.isEmpty)
    }

    @Test func storyboardSelectionPreservesAttachmentIdentityAndOmitsDetails() throws {
        let model = DockModel(initialSessionID: "example", loadArchives: false)
        defer {
            model.clearPendingImages()
            model.shutdown()
        }
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        let pins = BrowserReviewPins()
        pins.bind(owner)
        let note = try annotation(page: pins.pageID)
        let image = try screenshot()
        for id in 1...2 {
            #expect(pins.begin(note, current: owner))
            #expect(pins.finish(note, image: image, page: pins.pageID, current: owner) == id)
            pins.share(id, screenshot: id == 2, details: false)
        }
        pins.move(2, by: -1)
        let preview = pins.previewText
        #expect(preview.contains("Step 1 · Pin 2") && !preview.contains("#save") && !preview.contains(url))
        #expect(pins.stage(in: model, current: owner))
        #expect(model.attachedContexts.last?.body == preview)
        #expect(model.attachedContexts.last?.browserReviewImages?[2] == model.pendingImages.first?.id)
        #expect(model.pendingImages.count == 1)
    }

    @Test func sameURLAcrossSessionsGatewaysAndResumesDoesNotTransferPins() throws {
        var gateway = GatewayConnectionSettings()
        gateway.mode = .remote
        gateway.remoteURL = "https://remote.example"
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        let remote = DockModel(initialSessionID: "review", loadArchives: false, secondaryGatewaySettings: gateway)
        let other = DockModel(initialSessionID: "other", loadArchives: false)
        defer {
            model.shutdown()
            remote.shutdown()
            other.shutdown()
        }
        let pins = BrowserReviewPins()
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        pins.bind(owner)
        let note = try annotation(page: pins.pageID)
        let image = try screenshot()
        #expect(pins.begin(note, current: owner))
        #expect(pins.finish(note, image: image, page: pins.pageID, current: owner) == 1)
        model.sessionResumeGeneration += 1
        for destination in [remote, other, model] {
            #expect(!pins.stage(in: destination, current: owner))
            #expect(destination.attachedContexts.isEmpty && destination.pendingImages.isEmpty)
        }
        pins.bind(BrowserReviewPins.Owner(model: remote, url: url))
        #expect(pins.pins.isEmpty)
    }

    @Test func repeatedInputCapsRetainedPinsTextAndScreenshotSize() throws {
        let model = DockModel(initialSessionID: "review", loadArchives: false)
        defer { model.shutdown() }
        let owner = try #require(BrowserReviewPins.Owner(model: model, url: url))
        let pins = BrowserReviewPins()
        pins.bind(owner)
        let note = try annotation(page: pins.pageID)
        let bounded = try screenshot(width: BrowserReviewPins.maximumPixels)
        let oversized = try screenshot(width: BrowserReviewPins.maximumPixels + 1)
        var accepted = 0
        for index in 0..<10_000 where pins.begin(note, current: owner) {
            let image = index == 0 ? oversized : bounded
            if pins.finish(note, image: image, page: pins.pageID, current: owner) != nil { accepted += 1 }
        }
        #expect(accepted == BrowserReviewPins.maximumCount)
        #expect(pins.pins.count == 8)
        #expect(pins.pins.first?.image == nil)
        #expect(pins.pins.last?.image?.width == 640)
        pins.edit(1, comment: String(repeating: "A", count: 32_000))
        #expect(pins.pins.first?.annotation.comment.count == 4_000)
        pins.remove(1)
        #expect(pins.begin(note, current: owner))
        #expect(pins.finish(note, image: bounded, page: pins.pageID, current: owner) == 9)
        let large = message(page: pins.pageID) + String(repeating: " ", count: 128 * 1024)
        #expect(BrowserPageMessage(json: large, page: pins.pageID) == nil)
    }
}
