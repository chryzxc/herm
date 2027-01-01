import AppKit
import SwiftTerm
import SwiftUI

@MainActor
final class GatewayTerminalSession: NSObject, ObservableObject, @preconcurrency TerminalViewDelegate {
    let view = ContextTerminalView(
        frame: .zero, font: .monospacedSystemFont(ofSize: 12, weight: .regular),
        options: TerminalOptions(scrollback: LocalTerminalSession.maxOutputLines))
    @Published private(set) var issue: String?
    @Published private(set) var isOpen = false
    private var socket: URLSessionWebSocketTask?
    private var input: AsyncStream<URLSessionWebSocketTask.Message>.Continuation?
    private var connection: Task<Void, Never>?
    private var terminalID: String?
    private var connectionID = UUID()
    private var dimensions = (80, 24)
    var environment: TerminalEnvironment?
    private(set) var reviewOutput = LocalTerminalSession.OutputBuffer()
    private var decoder = LocalTerminalSession.OutputDecoder()

    let owner: String
    private let gateway: HermesGateway
    fileprivate let cwd: String
    private let profileID: String?

    init(owner: String, gateway: HermesGateway, cwd: String, profileID: String?) {
        self.owner = owner
        self.gateway = gateway
        self.cwd = cwd
        self.profileID = profileID
        super.init()
        view.terminalDelegate = self
        view.setAccessibilityLabel("Remote terminal")
    }

    func start() {
        guard connection == nil else { return }
        reviewOutput.removeAll()
        decoder = LocalTerminalSession.OutputDecoder()
        issue = nil
        let attempt = UUID()
        connectionID = attempt
        let (stream, input) = AsyncStream.makeStream(
            of: URLSessionWebSocketTask.Message.self, bufferingPolicy: .bufferingOldest(128))
        self.input = input
        connection = Task { [weak self] in
            guard let self else { return }
            defer {
                if connectionID == attempt { disconnected() }
            }
            do {
                let socket = try await gateway.hostTerminal(cwd: cwd, profileID: profileID)
                guard !Task.isCancelled, connectionID == attempt else {
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
                self.socket = socket
                let handshakeDeadline = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    socket.cancel(with: .goingAway, reason: nil)
                }
                defer { handshakeDeadline.cancel() }
                let writer = Task {
                    do {
                        for await message in stream {
                            try Task.checkCancellation()
                            try await socket.send(message)
                        }
                    } catch {
                        socket.cancel(with: .goingAway, reason: nil)
                    }
                }
                defer { writer.cancel() }
                while !Task.isCancelled {
                    switch try await socket.receive() {
                    case .data(let bytes):
                        if isOpen { await deliverOutput(Array(bytes), for: attempt) }
                    case .string(let text):
                        if let started = try HermesHostTerminal.start(from: text) {
                            handshakeDeadline.cancel()
                            terminalID = started.terminalId
                            guard started.cwd == cwd else {
                                close()
                                issue = "The gateway could not open the chat’s working directory."
                                return
                            }
                            isOpen = true
                            resize(columns: dimensions.0, rows: dimensions.1)
                        } else if isOpen {
                            await deliverOutput(Array(text.utf8), for: attempt)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled, connectionID == attempt, issue == nil {
                    issue = isOpen ? "The remote terminal disconnected." : "The gateway could not open a terminal."
                }
            }
        }
    }

    private func deliverOutput(_ bytes: [UInt8], for attempt: UUID) async {
        await TerminalOutputDelivery.shared.deliver(bytes) { [weak self] chunk in
            guard let self, self.connectionID == attempt, self.isOpen else { return false }
            self.reviewOutput.append(LocalTerminalSession.cleanTerminalText(self.decoder.decode(Data(chunk))))
            self.view.receiveOutput(chunk)
            return true
        }
    }

    @discardableResult
    func close() -> Task<Void, Never>? {
        let closed = terminalID
        connectionID = UUID()
        connection?.cancel()
        disconnected()
        guard let closed else { return nil }
        return Task { [gateway, cwd, profileID] in
            guard let closing = try? await gateway.hostTerminal(cwd: cwd, profileID: profileID, closing: closed)
            else { return }
            let deadline = Task {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                closing.cancel(with: .goingAway, reason: nil)
            }
            defer {
                deadline.cancel()
                closing.cancel(with: .goingAway, reason: nil)
            }
            _ = await withTaskCancellationHandler {
                try? await closing.receive()
            } onCancel: {
                closing.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    private func disconnected() {
        isOpen = false
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        input?.finish()
        input = nil
        connection = nil
        terminalID = nil
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard isOpen else { return }
        if case .dropped = input?.yield(.data(Data(data))) {
            issue = "The remote terminal could not keep up with input. Reopen it to continue."
            socket?.cancel(with: .goingAway, reason: nil)
        }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        resize(columns: newCols, rows: newRows)
    }

    private func resize(columns: Int, rows: Int) {
        dimensions = (columns, rows)
        if isOpen { input?.yield(HermesHostTerminal.resize(columns: columns, rows: rows)) }
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        view.showLinkMenu(link)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

struct GatewayTerminalView: View {
    @State private var finding = false
    @State private var errors = false
    @State private var comparing = false
    @ObservedObject var terminal: GatewayTerminalSession
    let conversation: DockModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let issue = terminal.issue {
                DockEmptyState(title: "Remote terminal unavailable", detail: issue, icon: .warning) {
                    Button("Retry") { terminal.start() }.buttonStyle(.dockSecondary)
                }
                .dockPadding(.vertical, DockSpacing.group)
            } else if !terminal.isOpen {
                DockLoadingState(title: "Connecting to remote terminal…")
            } else {
                HStack {
                    Button("Find") {
                        errors = false
                        finding = true
                    }.buttonStyle(.dockSecondary)
                        .keyboardShortcut("f", modifiers: .command)
                    Button("Errors") {
                        errors = true
                        finding = true
                    }.buttonStyle(.dockSecondary)
                    Button("Compare") { comparing = true }.buttonStyle(.dockSecondary)
                        .dockPopover(isPresented: $comparing, arrowEdge: .bottom) {
                            if let current = terminal.environment { TerminalEnvironmentComparison(current: current) }
                        }
                }
                if finding {
                    TerminalReviewBar(
                        canvas: terminal.view,
                        output: { (terminal.reviewOutput.text, terminal.reviewOutput.discarded) },
                        errors: $errors, close: { finding = false })
                }
                SessionTerminalCanvas(
                    terminalView: terminal.view, conversation: conversation, sessionOwner: terminal.owner,
                    directory: terminal.cwd, remoteSession: conversation.gatewaySettings.mode != .local)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            terminal.environment = TerminalEnvironment(
                settings: conversation.gatewaySettings, directory: terminal.cwd,
                workspace: conversation.sessionWorkspace)
            if terminal.issue == nil { terminal.start() }
        }
    }
}
