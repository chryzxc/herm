import AppKit
import SwiftUI
import Testing
import Vision

@testable import Herm

@MainActor
@Suite(.serialized)
struct WorkspaceFoundationRenderTests {
    @Test func composerQuotaUsesKnownRouteWhileCatalogLoads() async throws {
        _ = NSApplication.shared
        let name = "ComposerQuota.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let savedTheme = DockThemeRuntime.current
        DockThemeRuntime.current = .clean
        defer { DockThemeRuntime.current = savedTheme }
        let model = DockModel(defaults: defaults, initialSessionID: "quota-fixture", rpcClient: FoundationFixtureRPC())
        defer { model.shutdown() }
        model.sessionModelOptionID = HermesModelOption(provider: "openai-codex", model: "fixture-model").id
        model.isLoadingRuntimeModelOptions = true
        let control = ControlCenterModel()
        control.providerQuotas = [
            ProviderQuotaSnapshot(
                provider: "codex", displayName: "Codex", model: nil, updatedAt: .now,
                windows: [
                    ProviderQuotaWindow(
                        id: "weekly", label: "Weekly", remainingPercent: 36, remainingDisplay: nil,
                        limitDisplay: nil, resetsAt: nil, resetsDisplay: nil)
                ], safeDetail: nil)
        ]
        let speech = SpeechInput()
        let bots = BotModeModel()
        func content(width: CGFloat) -> some View {
            ChatComposerView(
                model: model, composer: model.composer, speechInput: speech, botMode: bots,
                onStop: {}, controlCenter: control
            )
            .frame(width: width, height: 220)
            .defaultAppStorage(defaults)
            .transaction { $0.disablesAnimations = true }
            .dockThemedRoot()
        }
        let host = NSHostingView(rootView: content(width: 550))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 550, height: 220),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        #expect(try await showsQuotaRing())
        model.sessionModelOptionID = HermesModelOption(provider: "custom", model: "fixture-model").id
        #expect(try await !showsQuotaRing())
        model.sessionModelOptionID = HermesModelOption(provider: "openai-codex", model: "fixture-model").id
        #expect(try await showsQuotaRing())
        defaults.set(false, forKey: ChatQuotaSettingsKey.chip)
        #expect(try await !showsQuotaRing())

        defaults.set(true, forKey: ChatQuotaSettingsKey.chip)
        model.sessionContextUsage = ("quota-fixture", 21, 100)
        model.status = .working
        model.draft = "Continue the current turn"
        window.setContentSize(CGSize(width: 280, height: 220))
        host.rootView = content(width: 280)
        let narrow = try await capture(snapshotName: "composer-narrow-controls.png")
        let image = try #require(narrow.cgImage)
        // The compact percentage is smaller than Vision's default minimum text height.
        let scaled = try #require(
            CGContext(
                data: nil, width: image.width * 4, height: image.height * 4, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        scaled.draw(image, in: CGRect(x: 0, y: 0, width: scaled.width, height: scaled.height))
        // The scaled fixture has high-contrast, single-line text. Use the fast
        // recognizer off the main actor to avoid blocking on model startup.
        let snapshot = try #require(scaled.makeImage())
        let labels = try await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.minimumTextHeight = 0.01
            try VNImageRequestHandler(cgImage: snapshot).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        }.value
        #expect(labels.contains { $0.contains("fixture-model") }, "Missing model from the narrow composer: \(labels)")
        #expect(!labels.contains { $0.contains("36%") || $0.contains("Weekly") || $0.contains("21%") })

        func showsQuotaRing() async throws -> Bool {
            let bitmap = try await capture()
            // In this fixture only the healthy quota arc uses green ink.
            return (0..<bitmap.pixelsHigh).contains { y in
                (0..<bitmap.pixelsWide).contains { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return color.greenComponent - max(color.redComponent, color.blueComponent) > 0.12
                }
            }
        }

        func capture(snapshotName: String? = nil) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let snapshotName, let path = ProcessInfo.processInfo.environment["HERM_FOUNDATION_UI_DIR"] {
                let directory = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try #require(bitmap.representation(using: .png, properties: [:])).write(
                    to: directory.appendingPathComponent(snapshotName))
            }
            return bitmap
        }
    }

    @Test func shortDraftDoesNotExpandComposer() async throws {
        _ = NSApplication.shared
        let name = "ComposerSizing.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            defaults: defaults, initialSessionID: "sizing-fixture", rpcClient: FoundationFixtureRPC())
        defer { model.shutdown() }
        let composer = ChatComposerView(
            model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(), onStop: {})
        let host = NSHostingView(
            rootView: VStack {
                Spacer()
                composer
            }.frame(width: 600, height: 500).dockThemedRoot())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func find(_ view: NSView) -> ComposerInputTextView? {
            if let text = view as? ComposerInputTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        let scroll = try #require(text.enclosingScrollView)
        let initialHeight = scroll.frame.height
        window.makeFirstResponder(text)
        for character in "This" {
            text.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        #expect(abs(scroll.frame.height - initialHeight) < 1)
    }
    @Test func newlineOnlyDraftGrowsButIsNotSendableAndClearsToMinimum() async throws {
        _ = NSApplication.shared
        let name = "ComposerNewlines.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            defaults: defaults, initialSessionID: "sizing-fixture", rpcClient: FoundationFixtureRPC())
        defer { model.shutdown() }
        let composer = ChatComposerView(
            model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(), onStop: {})
        let host = NSHostingView(
            rootView: VStack {
                Spacer()
                composer
            }
            .frame(width: 600, height: 500)
            .transaction { $0.disablesAnimations = true }
            .dockThemedRoot())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func find(_ view: NSView) -> ComposerInputTextView? {
            if let text = view as? ComposerInputTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        func waitFor(_ stage: String, details: @autoclosure () -> String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition(), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(condition(), "\(stage): \(details())")
        }
        try await waitFor("Mount native editor", details: "Text view found: \(find(host) != nil)") {
            find(host)?.enclosingScrollView != nil
        }
        let text = try #require(find(host))
        let scroll = try #require(text.enclosingScrollView)
        func editorState(expected: String) -> String {
            "Model matches: \(model.composer.text == expected), native text matches: \(text.string == expected), "
                + "height: \(scroll.frame.height), minimum: \(ComposerLayout.minHeight), same editor: \(find(host) === text)"
        }
        let newlines = "\n\n\n"
        model.composer.text = newlines
        try await waitFor("Grow newline-only draft", details: editorState(expected: newlines)) {
            text.string == newlines && scroll.frame.height > ComposerLayout.minHeight
        }
        #expect(!ComposerLayout.hasSendableText(model.composer.text))
        model.composer.text = ""
        try await waitFor("Clear back to minimum", details: editorState(expected: "")) {
            text.string.isEmpty && abs(scroll.frame.height - ComposerLayout.minHeight) < 1
        }
        #expect(find(host) === text)
    }

    @Test func multilineComposerKeepsLastLineVisible() async throws {
        _ = NSApplication.shared
        let oldTheme = DockThemeRuntime.current
        DockThemeRuntime.current = .notebook
        DockThemeRuntime.revision &+= 1
        defer {
            DockThemeRuntime.current = oldTheme
            DockThemeRuntime.revision &+= 1
        }
        let name = "ComposerMultiline.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            defaults: defaults, initialSessionID: "sizing-fixture", rpcClient: FoundationFixtureRPC())
        defer { model.shutdown() }
        let widths: [CGFloat] = [420, 790]
        let variants = widths.flatMap { width in
            [DockWorkspaceScale.defaultTextSize, DockWorkspaceScale.compactTextSize].map { (width, $0) }
        }
        for (width, scale) in variants {
            model.draft = ""
            let composer = ChatComposerView(
                model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(), onStop: {})
            let host = NSHostingView(
                rootView: VStack {
                    Spacer()
                    composer
                }
                .frame(width: width, height: 500)
                .environment(\.dockWorkspaceScale, CGFloat(scale))
                .background(Color.dockOpaqueCanvas).dockThemedRoot())
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 500),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            func find(_ view: NSView) -> ComposerInputTextView? {
                if let text = view as? ComposerInputTextView { return text }
                return view.subviews.lazy.compactMap(find).first
            }
            let text = try #require(find(host))
            let scroll = try #require(text.enclosingScrollView)
            window.makeFirstResponder(text)
            text.insertText(
                "/cpipe safely port the changes here of this PR to IC. This is a PR from CRX: climate/feat/ "
                    + "program-receipt-ai. Branch out from origin IC-develop and",
                replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(500))
            host.layoutSubtreeIfNeeded()
            expectRectangularEditorAncestors(text, host: host)
            let layout = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            layout.ensureLayout(for: container)
            // The height glides for 0.16s; a loaded CI runner can still be mid-animation
            // after a fixed sleep, so wait for the settled frame instead.
            let deadline = ContinuousClock.now + .seconds(3)
            while scroll.documentVisibleRect.maxY < layout.usedRect(for: container).maxY + 2,
                ContinuousClock.now < deadline
            {
                try await Task.sleep(for: .milliseconds(50))
                host.layoutSubtreeIfNeeded()
            }
            let glyphs = layout.glyphRange(
                forCharacterRange: NSRange(location: text.string.utf16.count - 1, length: 1),
                actualCharacterRange: nil)
            var lineRange = NSRange()
            _ = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: &lineRange)
            let last = layout.boundingRect(forGlyphRange: lineRange, in: container)
                .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            #expect(
                scroll.documentVisibleRect.contains(last),
                "Last line is clipped at width \(width), scale \(scale)")
            #expect(
                scroll.documentVisibleRect.maxY >= layout.usedRect(for: container).maxY + 2,
                "Last line needs room for descenders")
            if let directory = ProcessInfo.processInfo.environment["CHAT_SNAPSHOT_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(
                    to: URL(fileURLWithPath: directory)
                        .appendingPathComponent("composer-\(Int(width))-\(scale).png"))
            }
        }
    }

    @Test func groupComposerShowsWholeLastLine() async throws {
        _ = NSApplication.shared
        let oldTheme = DockThemeRuntime.current
        DockThemeRuntime.current = .notebook
        DockThemeRuntime.revision &+= 1
        defer {
            DockThemeRuntime.current = oldTheme
            DockThemeRuntime.revision &+= 1
        }
        let name = "GroupComposerClipping.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = GroupChatStore(defaults: defaults)
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "composer-clipping-fixture",
            toolbar: { title, _ in title }, onDisbanded: {}
        )
        .environment(\.dockHostVisible, false)
        .environment(\.dockWorkspaceScale, CGFloat(DockWorkspaceScale.compactTextSize))
        .frame(width: 420, height: 500)
        .dockThemedRoot()
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func find(_ view: NSView) -> ComposerInputTextView? {
            if let text = view as? ComposerInputTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        let scroll = try #require(text.enclosingScrollView)
        let idleHeight = scroll.contentView.bounds.height
        try capture("group-notebook-420-compact-idle")
        window.makeFirstResponder(text)
        text.insertText(
            "/cpipe safely port the changes here of this PR to IC. This is a PR from CRX: climate/feat/ "
                + "program-receipt-ai. Branch out from origin IC-develop and",
            replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(700))
        host.layoutSubtreeIfNeeded()
        expectRectangularEditorAncestors(text, host: host)
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(
            forCharacterRange: NSRange(location: text.string.utf16.count - 1, length: 1),
            actualCharacterRange: nil)
        var lineRange = NSRange()
        _ = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: &lineRange)
        let line = layout.boundingRect(forGlyphRange: lineRange, in: container)
            .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        #expect(scroll.documentVisibleRect.contains(line))
        text.insertText(
            String(repeating: "\nLong line with gypqj descenders", count: 16) + "\n",
            replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(700))
        host.layoutSubtreeIfNeeded()
        text.scrollRangeToVisible(NSRange(location: text.string.utf16.count, length: 0))
        layout.ensureLayout(for: container)
        let caretLine = layout.extraLineFragmentUsedRect.offsetBy(
            dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        #expect(scroll.contentView.bounds.height >= ComposerLayout.maxHeight - 1)
        #expect(scroll.contentView.bounds.height <= ComposerLayout.maxHeight)
        #expect(caretLine.height > 0)
        #expect(caretLine.minY >= scroll.documentVisibleRect.minY)
        #expect(caretLine.maxY <= scroll.documentVisibleRect.maxY)
        try capture("group-notebook-420-compact")
        text.insertText("", replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        #expect(text.string.isEmpty)
        #expect(scroll.contentView.bounds.height == idleHeight)

        func capture(_ name: String) throws {
            guard let directory = ProcessInfo.processInfo.environment["CHAT_SNAPSHOT_DIR"] else { return }
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    private func expectRectangularEditorAncestors(_ text: NSTextView, host: NSView) {
        var view: NSView? = text
        while let current = view, current !== host {
            #expect(current.layer?.mask == nil, "Editor ancestor has a nonrectangular layer mask")
            view = current.superview
        }
    }

    @Test func preferenceRowsSupportEmptyConditionalAndMultipleControls() {
        for width: CGFloat in [300, 700] {
            for visible in [false, true] {
                let rows = VStack(spacing: 0) {
                    SettingsPreferenceRow(title: "Status display", detail: "Choose a display below.") {
                        EmptyView()
                    }
                    SettingsPreferenceRow(title: "Conditional", detail: "Optional controls") {
                        if visible { Text("Available") }
                    }
                    SettingsPreferenceRow(
                        title: "Multiple",
                        detail: "Keep both controls visible while the description wraps on narrow windows."
                    ) {
                        Text("First")
                        Text("Second")
                    }
                }.frame(width: width)
                let host = NSHostingView(rootView: rows)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize.height.isFinite)
                #expect(host.fittingSize.height >= 156)

                let padded = NSHostingView(
                    rootView: rows.environment(\.settingsPreferenceRowVerticalInset, DockSpacing.tight)
                )
                #expect(abs(padded.fittingSize.height - host.fittingSize.height - 6 * DockSpacing.tight) < 1)
            }
        }
    }

    @Test func appearancePreferenceContentLaysOut() {
        for width: CGFloat in [360, 700] {
            let host = NSHostingView(
                rootView: VStack {
                    DensitySettings()
                    NotchDisplaySettings()
                }.frame(width: width))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height.isFinite)
            #expect(host.fittingSize.height > 0)
        }
    }

    @Test func preferenceControlsStackOnlyWhenTheyNeedSpace() {
        for (width, controlWidth, stacked) in [(300.0, 52.0, false), (300, 220, true), (600, 220, false)] {
            let probe = FoundationControlView()
            let host = NSHostingView(
                rootView: SettingsPreferenceRow(title: "Default view", detail: "Choose the starting workspace.") {
                    FoundationControlProbe(view: probe).frame(width: controlWidth, height: 28)
                }.frame(width: width))
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let control = probe.convert(probe.bounds, to: host)
            #expect(abs(control.width - controlWidth) < 1)
            #expect(host.bounds.contains(control))
            if stacked {
                #expect(abs(control.midY - host.bounds.midY) > 8)
            } else {
                #expect(abs(control.midY - host.bounds.midY) < 1)
            }
        }
    }

    @Test func renderSharedGroupsAndBoundBusyComposer() async throws {
        let savedTheme = DockThemeRuntime.current
        let savedAppearance = NSApplication.shared.appearance
        defer {
            DockThemeRuntime.current = savedTheme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = savedAppearance
        }
        let directory = ProcessInfo.processInfo.environment["HERM_FOUNDATION_UI_DIR"].map {
            URL(fileURLWithPath: $0)
        }
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let name = "FoundationFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            defaults: defaults, initialSessionID: "foundation-fixture", rpcClient: FoundationFixtureRPC())
        defer { model.shutdown() }
        let bots = BotModeModel()
        let speech = SpeechInput()
        for (theme, dark) in [
            (DockThemeID.glass, false), (.glass, true), (.clean, false), (.mono, true),
            (.swiss, false), (.eInk, false), (.origami, false),
        ] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for width: CGFloat in [360, 900] {
                let groups = VStack(alignment: .leading, spacing: DockSpacing.section) {
                    SettingsSection(title: "Replies", subtitle: "Conversation preferences", tint: .dockAccent) {
                        SettingsPreferenceRow(
                            title: "Generative UI",
                            detail: "Show interactive content and structured answers in this conversation."
                        ) { Toggle("Generative UI", isOn: .constant(true)).labelsHidden().toggleStyle(.switch) }
                    }
                    SettingsSection(title: "Workspace", subtitle: "", tint: .dockAccent) {
                        SettingsPreferenceRow(
                            title: "Default view", detail: "Choose how the workspace opens."
                        ) {
                            Picker("Default view", selection: .constant(0)) {
                                Text("Conversation").tag(0)
                                Text("Overview").tag(1)
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                        }
                    }
                    IntegrationInventoryRow(
                        title: "Project tools", detail: "Tools available for the selected workspace.",
                        selected: false, action: {}
                    ) { IntegrationCardIcon(symbol: .folder) }
                    SessionInspectorTabStrip(
                        tabs: ["Explorer", "Terminal", "Browser", "Artifacts"].enumerated().map { index, title in
                            SessionInspectorTabItem(
                                id: title, title: title, icon: .folder, isSelected: index == 0,
                                select: {}, close: {})
                        }, workspace: "fixture", reorder: { _, _ in false })
                }
                if let directory {
                    try await capture(
                        groups, width: width,
                        url: directory.appendingPathComponent("groups-\(theme)-\(dark)-\(Int(width)).png"))
                }
                var heights: [CGFloat] = []
                for count in [1, 12] {
                    model.queuedPrompts = []
                    model.status = .working
                    model.isSending = true
                    for index in 1...count {
                        model.draft = "Queued task \(index): review the workspace changes and report the result."
                        model.queueDraft()
                    }
                    model.draft = "Please keep the current changes focused."
                    let composer = ChatComposerView(
                        model: model, composer: model.composer, speechInput: speech, botMode: bots, onStop: {})
                    let size = try await capture(
                        composer, width: width,
                        url: directory?.appendingPathComponent("composer-\(theme)-\(dark)-\(Int(width))-\(count).png"))
                    heights.append(size.height)
                    #expect(model.currentSessionQueuedPrompts.count == count)
                }
                #expect(heights[1] <= heights[0] + 144, "A long queue must remain bounded above the input")
            }
        }
    }

    @discardableResult
    private func capture<V: View>(_ view: V, width: CGFloat, url: URL?) async throws -> CGSize {
        let host = NSHostingView(
            rootView: view.padding(16).frame(width: width).background(Color.dockOpaqueCanvas).dockThemedRoot())
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        if let url {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        return size
    }
}

@MainActor
private final class FoundationFixtureRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
}

private final class FoundationControlView: NSView {}

private struct FoundationControlProbe: NSViewRepresentable {
    let view: FoundationControlView
    func makeNSView(context: Context) -> FoundationControlView { view }
    func updateNSView(_ nsView: FoundationControlView, context: Context) {}
}
