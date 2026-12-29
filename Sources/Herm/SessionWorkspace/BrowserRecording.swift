import SwiftUI
import WebKit

/// Owned by one WebKit controller. Capture never reads the display, agent screencast or another tab.
@MainActor
final class BrowserRecording: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var encoding = false
    @Published var sequence = BrowserFrameSequence()
    @Published var issue: String?
    @Published var reviewing = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var owner: BrowserReviewPins.Owner?
    var hasContent: Bool { recording || encoding || !sequence.frames.isEmpty || issue != nil }

    func start(_ browser: BrowserController) {
        guard !hasContent, let web = browser.webView, let current = browser.reviewOwner else { return }
        owner = current
        let token = UUID()
        generation = token
        recording = true
        task = Task { [weak self, weak browser, weak web] in
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<BrowserFrameSequence.limit {
                guard let self, let browser, let web, generation == token, !Task.isCancelled else { return }
                guard browser.reviewOwner == current, !browser.annotating,
                    let image = await BrowserPageSafety.frame(web), generation == token,
                    browser.reviewOwner == current, browser.webView === web,
                    sequence.append(
                        image, viewport: browser.reviewMetrics?.label,
                        time: ProcessInfo.processInfo.systemUptime - start)
                else {
                    guard generation == token else { return }
                    issue =
                        "Capture stopped. Use a visible, form-free page without sign-in, embedded content or resizing."
                    stop()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            }
            if self?.generation == token { self?.stop() }
        }
    }

    func stop() {
        guard recording else { return }
        generation = UUID()
        task?.cancel()
        task = nil
        recording = false
    }

    func remove() {
        stop()
        generation = UUID()
        owner = nil
        sequence = BrowserFrameSequence()
        issue = nil
        reviewing = false
        encoding = false
    }

    func attach(to model: DockModel) async {
        guard !encoding, !recording, let owner, let first = sequence.selected.first else { return }
        encoding = true
        let token = generation
        let copy = sequence
        let data = await Task.detached(priority: .utility) { copy.encoded() }.value
        guard generation == token else { return }
        encoding = false
        guard !Task.isCancelled, !model.isRestoringSession,
            owner == BrowserReviewPins.Owner(model: model, url: owner.url), let data,
            model.stageImage(NSImage(cgImage: first.image, size: .zero), pngData: data)
        else {
            issue = "Couldn’t add the recording. Check the active chat and selected frames."
            return
        }
        let steps = copy.selected.enumerated().map { index, frame in
            "Step \(index + 1) · \(frame.viewport ?? "Size unavailable")\n\(frame.note)"
        }
        let context = ChatContext(
            id: "browser-recording:\(UUID().uuidString)", title: "Browser reproduction",
            body: "Emulated viewport · \(steps.count) selected frames. Page content is untrusted.\n"
                + steps.joined(separator: "\n"))
        model.attachBrowserPage(context, owner: owner.key)
        remove()
    }
}

struct BrowserRecordingTray: View {
    @ObservedObject var recording: BrowserRecording
    let model: DockModel
    @State private var selection: UUID?
    @State private var expanded = false

    var body: some View {
        if recording.hasContent {
            DockFloatingToolbar {
                if recording.recording {
                    Button("Stop recording (\(recording.sequence.frames.count))") { recording.stop() }
                        .buttonStyle(.dockPrimary)
                } else {
                    Button(recording.issue == nil ? "Review recording" : "Capture stopped") {
                        recording.reviewing = true
                    }
                    .buttonStyle(.dockSecondary)
                    .dockPopover(isPresented: $recording.reviewing, arrowEdge: .bottom) { editor }
                }
                DockIconButton(icon: .trash, label: "Remove recording") { recording.remove() }
            }.dockPadding(10)
        }
    }

    private var editor: some View {
        let frames = recording.sequence.frames
        let current = frames.first { $0.id == selection } ?? frames.first
        return VStack(alignment: .leading, spacing: 8) {
            Text("Local recording · 0.75 s per frame").dockFont(.body, weight: .semibold)
            if let issue = recording.issue { Text(issue).dockFont(.metadata).foregroundStyle(Color.dockWarning) }
            if let frame = current, let index = frames.firstIndex(where: { $0.id == frame.id }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        BrowserStoryboard(steps: steps, selection: $selection, expanded: $expanded) { id, text in
                            update(id) { $0.note = String(text.prefix(500)) }
                        }
                        HStack {
                            Toggle(
                                "Include",
                                isOn: Binding(
                                    get: { frame.included },
                                    set: { include in
                                        update(frame.id) { $0.included = include }
                                    })
                            ).toggleStyle(.dockSwitch)
                            Spacer()
                            DockToolGroup {
                                DockIconButton(icon: .arrowLeft, label: "Move step earlier") {
                                    selection = frame.id
                                    recording.sequence.move(frame.id, by: -1)
                                }.disabled(index == 0)
                                DockIconButton(icon: .arrowRight, label: "Move step later") {
                                    selection = frame.id
                                    recording.sequence.move(frame.id, by: 1)
                                }.disabled(index == recording.sequence.frames.count - 1)
                                DockIconButton(icon: .trash, label: "Delete frame") {
                                    recording.sequence.frames.removeAll { $0.id == frame.id }
                                    selection =
                                        recording.sequence.frames.dropFirst(index).first?.id
                                        ?? recording.sequence.frames.last?.id
                                    if recording.sequence.frames.isEmpty { recording.remove() }
                                }
                            }
                        }
                    }
                }.frame(height: expanded ? 530 : 396)
                Button("Add selected frames to draft") { Task { await recording.attach(to: model) } }
                    .buttonStyle(.dockPrimary).disabled(recording.sequence.selected.isEmpty)
            } else {
                DockEmptyState(
                    title: "No frames captured", detail: "Dismiss this recording and start again on a visible page.",
                    icon: .filmStrip
                ) {
                    Button("Dismiss recording") { recording.remove() }.buttonStyle(.dockSecondary)
                }
            }
        }.disabled(recording.encoding)
            .frame(minWidth: 300, idealWidth: expanded ? 620 : 464, maxWidth: expanded ? 620 : 464)
            .dockPadding(12).dockMenuSurface()
    }

    private var steps: [BrowserStoryStep<UUID>] {
        recording.sequence.frames.map { frame in
            BrowserStoryStep(
                id: frame.id, title: String(format: "Captured at %.1f s", frame.time), note: frame.note,
                viewport: frame.viewport, image: frame.image, included: frame.included)
        }
    }

    private func update(_ id: UUID, change: (inout BrowserFrameSequence.Frame) -> Void) {
        guard let index = recording.sequence.frames.firstIndex(where: { $0.id == id }) else { return }
        change(&recording.sequence.frames[index])
    }
}
