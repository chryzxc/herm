import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct TurnActivityVisualTests {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func call(
        _ id: String, _ name: String, _ context: String, from: Double, to: Double?, outcome: String? = nil,
        timing: SessionTraceTiming? = .runtime, diff: String? = nil
    ) -> ActiveToolCall {
        var call = ActiveToolCall(
            id: id, name: name, input: "", context: context, startedAt: base.addingTimeInterval(from),
            isComplete: to != nil, completedAt: to.map { base.addingTimeInterval($0) }, diffPreview: diff,
            traceTiming: timing)
        call.traceOutcome = outcome
        return call
    }

    @Test func digestCountsAndPlacesEveryRecordedStep() {
        let digest = TurnActivityDigest([
            call("a", "read_file", "A.swift", from: 0, to: 2),
            call("b", "patch", "A.swift", from: 2, to: 4, diff: "--- a\n+++ b\n+one\n+two\n-old"),
            call("c", "terminal", "swift test", from: 4, to: 10, outcome: "Failed"),
        ])
        #expect(digest.counts.map(\.kind) == [.reading, .editing, .command])
        #expect(digest.added == 2 && digest.removed == 1 && digest.failures == 1)
        #expect(digest.marks.map(\.start) == [0, 0.2, 0.4])
        #expect(digest.marks.last?.end == 1 && digest.marks.last?.failed == true)
        #expect(digest.spokenSummary == "1 read, 1 edit, 1 command, 2 lines added, 1 removed, 1 failed")
    }

    @Test func timelineIsOmittedWhenAnyStepLacksARecordedTime() {
        let digest = TurnActivityDigest([
            call("a", "read_file", "", from: 0, to: 2), call("b", "terminal", "", from: 2, to: 9),
            call("c", "terminal", "", from: 9, to: 12, timing: .unavailable),
        ])
        #expect(digest.marks.isEmpty)
        #expect(digest.counts.map(\.count) == [1, 2])
    }

    @Test func stoppedWorkersLeaveTheLiveClock() throws {
        let end = base.addingTimeInterval(20)
        let peer = HermesSubagent(id: "peer", goal: "B", status: "running", startedAt: base)
        for raw in ["cancelled", "aborted", "interrupted", "completed", "failed"] {
            let status = try #require(DockModel.canonicalAgentStatus(raw))
            let stopped = HermesSubagent(id: "a", goal: "A", status: status, startedAt: base, completedAt: end)
            #expect(!stopped.isRunning)
            #expect(SubagentLanes.end(stopped) == end)
            let lanes = try #require(SubagentLanes([stopped, peer]))
            let later = base.addingTimeInterval(40)
            #expect(lanes.range(stopped, live: true, now: later) == 0...0.5)
            #expect(lanes.range(peer, live: true, now: later) == 0...1)
            #expect(stopped.elapsed(at: later) == 20)
            #expect(peer.elapsed(at: later) == 40)
            #expect(TurnActivityView.liveWorkers(["step": [stopped, peer]]) == ["step": [peer]])
            var final = peer
            final.status = "completed"
            final.durationSeconds = 40
            #expect(TurnActivityView.liveWorkers(["step": [stopped, final]]).isEmpty)
            let settled = try #require(SubagentLanes([stopped, final]))
            #expect(settled.range(stopped, live: false, now: later.addingTimeInterval(50)) == 0...0.5)
            var missing = stopped
            missing.completedAt = nil
            #expect(missing.elapsed(at: later) == nil)
            missing.startedAt = nil
            missing.durationSeconds = 20
            #expect(missing.elapsed(at: later) == 20)
        }
    }

    @Test func workerLanesUseReportedTimesOnly() throws {
        let done = HermesSubagent(
            id: "a", goal: "A", status: "completed", startedAt: base, durationSeconds: 10)
        let running = HermesSubagent(id: "b", goal: "B", status: "running", startedAt: base.addingTimeInterval(10))
        let unknownEnd = HermesSubagent(id: "c", goal: "C", status: "completed", startedAt: base)
        let lanes = try #require(SubagentLanes([done, running, unknownEnd]))
        let now = base.addingTimeInterval(20)
        #expect(lanes.range(done, live: true, now: now) == 0...0.5)
        #expect(lanes.range(running, live: true, now: now) == 0.5...1)
        #expect(lanes.range(unknownEnd, live: true, now: now) == nil)
        #expect(SubagentLanes([done]) == nil)
        #expect(SubagentLanes([done, HermesSubagent(id: "d", goal: "D", status: "running")]) == nil)
    }

    @Test func workerSummaryShowsReportedFactsOnly() {
        let bare = HermesSubagent(id: "a", goal: "A", status: "running")
        #expect(SubagentWorkerList.metrics(bare).isEmpty)
        let full = HermesSubagent(
            id: "b", goal: "B", status: "failed", model: "vendor/model-x", toolCount: 1, filesWritten: ["a", "b"])
        #expect(SubagentWorkerList.metrics(full) == "1 tool · 2 files written")
        #expect(SubagentWorkerList.tally([bare, full]).contains("1 "))
    }

    private func loops(in view: NSView) -> [BotExpressionLoopView] {
        if let face = view as? BotExpressionLoopView { return [face] }
        return view.subviews.flatMap { loops(in: $0) }
    }

    @Test func runningCardsShareOneRecordedMovingFace() throws {
        let workers = (0..<4).map {
            HermesSubagent(id: "\($0)", goal: "Lane", status: $0 == 3 ? "completed" : "running", startedAt: base)
        }
        // Exercise both preferences in this view only, independent of the runner's accessibility settings.
        func cards(reduceMotion: Bool) -> some View {
            SubagentWorkerList(workers: workers)
                .frame(width: 600)
                .environment(\.dockHostVisible, true)
                .environment(\._accessibilityReduceMotion, reduceMotion)
        }
        let host = NSHostingView(rootView: cards(reduceMotion: false))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        // The inner face hosts can finish layout on a later run-loop turn.
        func settledFaces(expecting count: Int) -> [BotExpressionLoopView] {
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                host.layoutSubtreeIfNeeded()
                let faces = loops(in: host)
                if faces.count == count { return faces }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            } while ContinuousClock.now < deadline
            return loops(in: host)
        }
        let faces = settledFaces(expecting: 3)
        try #require(faces.count == 3)
        let strips = faces.compactMap { $0.sprite.contents as AnyObject? }
        #expect(strips.count == 3 && strips.allSatisfy { $0 === strips[0] })

        host.rootView = cards(reduceMotion: true)
        let still = settledFaces(expecting: 0)
        #expect(still.isEmpty)
    }

    @Test func runningWorkerFollowsAppearanceChangesWithoutRestarting() async throws {
        let suite = "TurnActivityVisualTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearances = BotAppearanceStore(defaults: defaults)
        let worker = HermesSubagent(id: "sample", goal: "Review", status: "running")
        appearances[worker.id] = .scout  // A different profile happens to share the worker ID.
        let host = NSHostingView(
            rootView: SubagentAvatar(worker: worker, state: .running, appearanceStore: appearances)
                .environment(\.botExpressionLoops, true)
                .environment(\._accessibilityReduceMotion, false)
                .environment(\.dockHostVisible, true)
                .environment(\.dockChromeThemeOverride, .glass)
                .environment(\.colorScheme, .dark)
                .environment(\.displayScale, 2))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 60, height: 60),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        for preset in [BotAppearance.scout, .herm, .puff, .scout] {
            appearances.standard = preset
            let strip = BotExpressionStrip(
                seed: SubagentAvatar.defaultFaceSeed, appearance: preset, accessory: .none, mood: .tool,
                theme: DockThemeStore.shared.selectedThemeID, ink: .glass, scheme: .dark, size: 26, scale: 2)
            let expected = try #require(strip.image)
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                if loops(in: host).first?.sprite.contents as AnyObject? === expected { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(loops(in: host).first?.sprite.contents as AnyObject? === expected, "Expected \(preset.title)")
        }
    }

    @Test func recordedFaceMovesAndLoopsWithoutAJump() throws {
        let strip = BotExpressionStrip(
            seed: SubagentAvatar.defaultFaceSeed, appearance: .scout, accessory: .none, mood: .tool, theme: .glass,
            ink: .glass, scheme: .dark, size: 26, scale: 2)
        let image = try #require(strip.image)
        let side = image.width / BotExpressionStrip.frames
        #expect(side == image.height)
        let frames = try (0..<BotExpressionStrip.frames).map { index in
            let cell = try #require(
                image.cropping(to: CGRect(x: index * side, y: 0, width: side, height: side)))
            return try #require(NSBitmapImageRep(cgImage: cell).representation(using: .png, properties: [:]))
        }
        #expect(Set(frames).count > 10)
        #expect((0..<BotExpressionStrip.frames).contains { BotExpressionStrip.pose($0).blink < 0.7 })

        let view = BotExpressionLoopView(frame: NSRect(x: 0, y: 0, width: 37, height: 37))
        view.configure(image, frames: BotExpressionStrip.frames, phase: 0.5, playing: true)
        let loop = try #require(view.sprite.animation(forKey: BotExpressionLoopView.loopKey) as? CAKeyframeAnimation)
        #expect(loop.values?.count == BotExpressionStrip.frames)
        #expect(loop.calculationMode == .discrete)
        // Playing back to the start is what hides the seam.
        #expect(loop.autoreverses && loop.repeatCount == .infinity)
        view.configure(image, frames: BotExpressionStrip.frames, phase: 0.5, playing: false)
        #expect(view.sprite.animation(forKey: BotExpressionLoopView.loopKey) == nil)
        view.configure(image, frames: BotExpressionStrip.frames, phase: 0.5, playing: true)
        view.setFrameSize(CGSize(width: 44, height: 44))
        view.layoutSubtreeIfNeeded()
        let resumed = try #require(view.sprite.animation(forKey: BotExpressionLoopView.loopKey))
        #expect(resumed.beginTime == loop.beginTime && resumed.timeOffset == loop.timeOffset)
    }

    #if DEBUG
        @MainActor private final class Workers: ObservableObject { @Published var rows: [HermesSubagent] = [] }
        @MainActor private final class Counter { var rows = 0 }
        private struct WorkerListHost: View {
            @ObservedObject var workers: Workers
            var body: some View { SubagentWorkerList(workers: workers.rows).frame(width: 600) }
        }

        @Test func oneWorkersProgressRedrawsOnlyItsCard() async throws {
            let workers = Workers()
            workers.rows = (0..<6).map {
                HermesSubagent(id: "\($0)", goal: "Lane \($0)", status: "running", startedAt: base)
            }
            let counter = Counter()
            let host = NSHostingView(
                rootView: WorkerListHost(workers: workers)
                    .environment(\.conversationRowEvaluation) { name, _ in
                        if name == "subagent-row" { counter.rows += 1 }
                    })
            host.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let settled = counter.rows
            #expect(settled >= 6)
            // Longer than one clock tick: time passing never rebuilds a card.
            try await Task.sleep(for: .milliseconds(1_200))
            #expect(counter.rows == settled)

            workers.rows[2].latestActivity = "swift build"
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            #expect(counter.rows == settled + 1)
        }
    #endif

    @Test func latestReplyNamesItsRunningProcessOrLastStep() {
        var start = call("a", "terminal", "npm run build", from: 0, to: 1)
        start.result = #"{"output": "Background process started", "session_id": "proc_1", "pid": 7}"#
        let edit = call("b", "patch", "task.md", from: 1, to: 2)
        let thought = call("c", ActiveToolCall.thinkingName, "", from: 2, to: 3)
        let turn = [start, edit, thought]
        func process(_ id: String) -> ProcessSummary {
            ProcessSummary(id: id, name: "npm run build", state: "running", detail: nil, latestOutput: "Bundling")
        }
        #expect(TurnCurrentStep.lastStep(turn) == "Edit task.md")
        #expect(TurnCurrentStep.running([process("proc_9")], in: turn) == nil)
        let running = TurnCurrentStep.running([process("proc_1"), process("proc_9")], in: turn)
        #expect(running?.process.id == "proc_1")
        #expect(running?.since == start.startedAt)
        #expect(running?.others == 0)
        // A later turn that only checked on it cannot say when it started.
        var check = call("d", "process_manage", "", from: 4, to: 5)
        check.result = #"{"session_id": "proc_1", "status": "running"}"#
        #expect(TurnCurrentStep.running([process("proc_1")], in: [check])?.process.id == "proc_1")
        #expect(TurnCurrentStep.running([process("proc_1")], in: [check])?.since == nil)

        let shared = SessionBackgroundProcesses()
        shared.update([
            process("proc_1"), ProcessSummary(id: "proc_2", name: "x", state: "exited", detail: nil),
        ])
        #expect(shared.running.map(\.id) == ["proc_1"])
    }

    @Test func sharedWorkerSeedKeepsBlinksGraphiteCircle() {
        // Blink draws graphite only for this pair of traits.
        let genes = HermFaceGenes(id: SubagentAvatar.defaultFaceSeed)
        #expect(genes.body == .orb)
        #expect(genes.gray == 0)
        #expect(ProviderMark(modelName: "gpt-6.3-astra") == .openAI)
    }

    @Test(arguments: [
        ("terminal", "cd app && git status", ToolArtwork.Source.file("git")),
        ("terminal", "gh pr view 4", .brand("github")), ("terminal", "ls -la", .file("console")),
        ("terminal", "", .file("console")), ("execute_code", "print(1)", .file("python")),
        ("mcp__slack__post_message", "", .brand("slack-color")),
    ])
    func stepsShowTheRealMarkOfWhatTheyUsed(tool: String, context: String, expected: ToolArtwork.Source) {
        #expect(ToolArtwork.source(tool: tool, context: context) == expected)
        switch expected {
        case .file(let key): #expect(ArtifactFileIcon.inlineImage(named: key, size: 14) != nil)
        case .brand(let name): #expect(ProviderMark.image(named: name) != nil)
        }
    }

    /// AppKit draws an SVG it cannot fully parse as a speck instead of failing to load it.
    @Test(arguments: ["gemini-color", "github", "slack-color", "jira-color", "gitlab-color"])
    func brandArtworkFillsItsFrame(name: String) throws {
        let image = try #require(ProviderMark.image(named: name))
        let side = 48
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let columns = (0..<side).filter { x in
            (0..<side).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 }
        }
        #expect(columns.count > side / 2)
    }

    @Test func stepsWithoutBundledArtworkKeepTheirPlainIcon() {
        #expect(ToolArtwork.source(tool: "memory", context: "") == nil)
        #expect(ToolArtwork.source(tool: "mcp__unknown__run", context: "") == nil)
    }

    /// Opt-in: set `CHAT_SNAPSHOT_DIR` to a writable directory.
    @Test func renderConversationActivity() async throws {
        guard let directory = ProcessInfo.processInfo.environment["CHAT_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let old = DockThemeRuntime.current
        defer {
            DockThemeRuntime.current = old
            DockThemeRuntime.revision &+= 1
        }
        let now = Date()
        func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }
        let workers = [
            HermesSubagent(
                id: "w1", name: "Schema audit", goal: "Audit the schema", status: "completed", model: "anthropic/opus",
                startedAt: ago(140), durationSeconds: 71, toolCount: 14, summary: "Two unused columns in sessions",
                inputTokens: 41200, outputTokens: 2300),
            HermesSubagent(
                id: "w2", goal: "Check every caller of the upload route for missing access checks", status: "running",
                model: "gpt-6.3-astra", startedAt: ago(138), toolCount: 9,
                latestActivity: "Reading server/routes/uploads.ts", inputTokens: 18000, outputTokens: 900),
            HermesSubagent(
                id: "w3", name: "Browser pass", goal: "Browser", profileID: "reviewer", status: "failed",
                model: "google/gemini-3-pro", startedAt: ago(96),
                durationSeconds: 22, toolCount: 3, summary: "The preview server did not answer"),
        ]
        var download = call("p", "terminal", "npm run build", from: 0, to: nil)
        download = ActiveToolCall(
            id: "p", name: "terminal", input: "", context: "npm run build", startedAt: ago(12), isComplete: false)
        download.progress = ToolCallProgress(payload: ["percent": 62, "message": "Bundling"])
        var search = call("s", "web_search", "swiftui layout", from: 3, to: 8)
        search.resultNote = "8 results"
        var failed = call("t", "terminal", "swift test", from: 20, to: 44, outcome: "Failed")
        failed.resultNote = "Exit code 1"
        search.applyOutcome([
            "data": [
                "web": ["developer.apple.com", "swift.org", "github.com", "forums.swift.org", "wwdc.io", "a.dev"].map {
                    ["url": "https://\($0)/x", "title": $0]
                }
            ]
        ])
        failed.applyOutcome([
            "exit_code": 1,
            "output":
                "Building for debugging...\nApp.swift:12:9: error: cannot find 'route' in scope\nerror: fatalError",
        ])
        var retest = call("t2", "terminal", "npx vitest run", from: 46, to: 58)
        retest.applyOutcome(["exit_code": 0, "output": "Tests  1 failed | 2 skipped | 86 passed (89)"])
        var commit = call("g", "terminal", "git commit -m x", from: 58, to: 59)
        commit.applyOutcome([
            "exit_code": 0,
            "output":
                "[main 0bc92674] fix(uploads): check access before saving\n 2 files changed, 21 insertions(+), 4 deletions(-)",
        ])
        var opened = call("o", "terminal", "gh pr create --draft", from: 59, to: 62)
        opened.applyOutcome(["exit_code": 0, "output": "https://github.com/acme/app/pull/4878"])
        let delegate = call("d", "delegate_task", "Audit uploads", from: 44, to: 46)
        let finished = [
            call("h", ActiveToolCall.thinkingName, "", from: 0, to: 3), search,
            call("r", "read_file", "Sources/App.swift", from: 8, to: 10),
            call("e", "patch", "Sources/App.swift", from: 10, to: 20, diff: "+one\n+two\n+three\n-old"), failed,
            delegate, retest, commit, opened,
        ]
        let running = [search, finished[2], finished[3], download]
        let replied = BotActivityRecord(
            originSessionID: "s", botID: "b", botName: "Reviewer", summary: "Review the upload fix", state: .completed,
            createdAt: ago(90), updatedAt: ago(12), result: "Approved. Both routes check access first.\nDetails follow."
        )
        let changes = (1...3).map { index in
            ConversationChangeSummary.Row(
                path: "Sources/File\(index).swift",
                previews: [String(repeating: "+a\n", count: index * 7) + String(repeating: "-b\n", count: 4)])
        }
        let plan = TodoPlan(
            sessionID: "s",
            items: [
                .init(content: "Read the routes", status: "completed"),
                .init(content: "Add the access check", status: "in_progress"),
                .init(content: "Cover it with tests", status: "pending"),
            ])
        let router = RichHostActionRouter(features: [
            .init(kind: .plan, ids: { ["p"] }, resolve: { _ in .init(plan: plan) {} }),
            .init(kind: .subagent, ids: { ["w"] }, resolve: { _ in .init(subagent: workers[0]) {} }),
        ])
        func reply(_ text: String, _ turn: TurnActivityView, seconds: Double) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                ConversationMessageRow(
                    message: ChatMessage(role: .hermes, text: text, responseDuration: seconds, activity: turn.activity),
                    isStreamingMessage: false, streamingText: nil, activeBotProfileID: nil,
                    botsByID: [:], avatarImages: [:], botRosterRevision: 0, onImagePreview: { _ in })
                turn.dockPadding(.horizontal, 4)
            }
        }
        let attached = TurnActivityView(
            activity: finished, runningSince: nil, duration: 2400, isAttached: true, workers: ["d": [workers[0]]])
        let plain = TurnActivityView(
            activity: Array(finished.prefix(5)), runningSince: nil, duration: 1660, isAttached: true)
        var background = call("bg", "terminal", "npm run build", from: 60, to: 61)
        background.result = #"{"session_id": "proc_1"}"#
        let left = SessionBackgroundProcesses()
        left.update([
            ProcessSummary(
                id: "proc_1", name: "npm run build", state: "running", detail: nil,
                latestOutput: "Bundling 412 of 980 modules")
        ])
        let latestRunning = TurnActivityView(
            activity: Array(finished.prefix(5)) + [background], runningSince: nil, duration: 1660, isAttached: true,
            isLatest: true, backgroundProcesses: left)
        let latestDone = TurnActivityView(
            activity: Array(finished.prefix(4)), runningSince: nil, duration: 1660, isAttached: true, isLatest: true,
            backgroundProcesses: SessionBackgroundProcesses())
        func messaged(open: Bool) -> TurnActivityView {
            TurnActivityView(
                activity: [finished[0], call("dm", "message_agent", "", from: 40, to: 41), finished[1]],
                runningSince: nil, duration: 133, isAttached: true, expandsByDefault: open,
                dispatches: ["dm": replied])
        }
        for theme: DockThemeID in [.warmLight, .island, .glass, .notebook] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            for width: CGFloat in [360, 760] {
                let height: CGFloat = 3200
                let view = VStack(alignment: .leading, spacing: 18) {
                    reply("The build is running.", latestRunning, seconds: 133)
                    reply("Updated the app.", latestDone, seconds: 133)
                    reply("Asked Reviewer to check it.", messaged(open: false), seconds: 133)
                    reply("Asked Reviewer to check it.", messaged(open: true), seconds: 133)
                    reply(
                        "Review 3 exited 0, but the supervisor never recorded it. I'm reading the loop.", plain,
                        seconds: 1660)
                    reply(
                        "The upload fix is in, and both routes now check access before saving.\n\n### What changed\n\nThe check runs first, so a refused upload no longer leaves a file behind.",
                        attached, seconds: 2400)
                    TurnActivityView(
                        activity: finished, runningSince: nil, duration: 46, expandsByDefault: true,
                        workers: ["d": workers])
                    TurnActivityView(activity: finished, runningSince: nil, duration: 46, workers: ["d": [workers[1]]])
                    TurnActivityView(activity: running, runningSince: ago(12), duration: nil)
                    BotDispatchCard(records: [replied])
                    ConversationChangesCard(files: changes)
                    RichConnectedRecordView(target: .init(kind: .plan, id: "p"))
                    RichConnectedRecordView(target: .init(kind: .subagent, id: "w"))
                    Spacer(minLength: 0)
                }
                .dockPadding(16)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(Color.dockCanvas)
                .environment(\.richHostActionRouter, router)
                .dockThemedRoot()
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: width, height: height)
                let window = NSWindow(
                    contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(500))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(
                    to: URL(fileURLWithPath: directory)
                        .appendingPathComponent("activity-\(theme.rawValue)-\(Int(width)).png"))
            }
        }
    }
}
