import AppKit
import SwiftUI

/// A renderer can request an action, but only this app-drawn sheet can authorize it.
@MainActor
final class GeneratedHTMLActionApproval {
    enum Action {
        case submitPrompt(prompt: String, conversation: String)
        case openLink(url: URL, source: String)
    }

    /// The one request on screen. `respond` answers it once; afterwards it does nothing.
    struct Request {
        let title: String
        let source: String
        /// Exactly what will be sent or opened.
        let text: String
        let confirm: String
        let respond: (Bool) -> Void

        fileprivate init(_ action: Action, respond: @escaping (Bool) -> Void) {
            switch action {
            case .submitPrompt(let prompt, let conversation):
                title = "Send message from widget?"
                source = "Conversation: \(conversation)"
                text = prompt
                confirm = "Send message"
            case .openLink(let url, let view):
                title = "Open external link?"
                source = "App view: \(view)"
                text = url.absoluteString
                confirm = "Open link"
            }
            self.respond = respond
        }
    }

    private(set) static var current: Request?
    private var observer: NSObjectProtocol?
    private var lease: UUID?

    func approve(_ action: Action, window: NSWindow?) async -> Bool {
        guard Self.current == nil, let window, window.isVisible, window.attachedSheet == nil else { return false }
        let lease = UUID()
        self.lease = lease
        return await withCheckedContinuation { continuation in
            var sheet: NSWindow?
            let request = Request(action) { approved in
                guard self.lease == lease else { return }
                self.lease = nil
                if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
                self.observer = nil
                Self.current = nil
                if let sheet { window.endSheet(sheet) }
                sheet = nil
                continuation.resume(returning: approved)
            }
            Self.current = request
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidate() }
            }
            let panel = DockDialogWindow.make(GeneratedHTMLApprovalDialog(request: request))
            sheet = panel
            window.beginSheet(panel)
        }
    }

    func invalidate() {
        if lease != nil { Self.current?.respond(false) }
    }
}

private struct GeneratedHTMLApprovalDialog: View {
    let request: GeneratedHTMLActionApproval.Request
    @State private var approved = ApprovalFlag()

    /// The button's action runs before the dialog closes, and closing is what answers the request.
    private final class ApprovalFlag { var value = false }

    var body: some View {
        DockDialog(
            title: request.title, fallback: "Cancel", confirmsOnReturn: false,
            close: { request.respond(approved.value) },
            actions: { Button(request.confirm) { approved.value = true } },
            message: {
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    Text(request.source)
                    ScrollView {
                        Text(verbatim: request.text).textSelection(.enabled).foregroundStyle(Color.dockPrimaryText)
                            .frame(maxWidth: .infinity, alignment: .leading).dockPadding(DockSpacing.control)
                    }
                    .frame(height: 140).dockWell(.sunken)
                }
            })
    }
}
