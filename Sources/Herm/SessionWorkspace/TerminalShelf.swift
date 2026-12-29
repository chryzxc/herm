import Combine
import SwiftTerm
import SwiftUI

struct TerminalEnvironment: Hashable {
    let host: String
    let transport: String
    let shell: String
    let directory: String
    let branch: String
    let runtime: String
    var title: String { host + " · " + directory }

    init(settings: GatewayConnectionSettings, directory: String, workspace: HermesSessionWorkspace? = nil) {
        let matching = workspace?.cwd == directory ? workspace : nil
        branch = matching?.branch.map(HermesDiagnosticsService.safeSummary) ?? "Not reported"
        runtime = matching?.terminalBackend.map(HermesDiagnosticsService.safeSummary) ?? "Not reported"
        transport = settings.mode.rawValue
        switch settings.mode {
        case .local:
            host = "This Mac"
            shell = "zsh · login"
        case .ssh:
            host = settings.sshDestination.host
            shell = "Host login shell"
        case .remote, .cloud:
            host = URLComponents(string: settings.remoteURL)?.host ?? "Gateway"
            shell = "Not reported"
        }
        self.directory = directory.isEmpty ? "Remote home" : HermesDiagnosticsService.safeSummary(directory)
    }

    func compared(to other: Self) -> [(String, String, String)] {
        [
            ("Host", host, other.host), ("Transport", transport, other.transport),
            ("Shell", shell, other.shell), ("Backend", runtime, other.runtime),
            ("Start folder", directory, other.directory), ("Branch", branch, other.branch),
        ]
    }
}

struct TerminalEnvironmentComparison: View {
    let current: TerminalEnvironment
    @State private var other: TerminalEnvironment?
    @State private var choices: [TerminalEnvironment] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compare terminal settings").dockFont(.body, weight: .semibold)
            if let destination = other ?? choices.first {
                DockMenu(outlined: true) {
                    ForEach(choices, id: \.self) { choice in
                        DockMenuCheckRow(title: choice.title, isSelected: destination == choice) { other = choice }
                    }
                } label: {
                    Text(destination.title).lineLimit(1).truncationMode(.middle)
                }
                TerminalEnvironmentSummary(entries: current.compared(to: destination))
                Text("Current shell on the left. Differences are bold. No environment variables or credentials.")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            } else {
                Text("Open a terminal in another folder or on another machine to compare launch settings.")
                    .dockFont(.body)
            }
        }
        .frame(width: 420, alignment: .leading).dockPadding(12).dockMenuSurface()
        .onAppear { choices = TerminalWorkspaceStore.shared.environments.filter { $0 != current } }
    }
}

struct TerminalShelf: View {
    let session: LocalTerminalSession
    let scope: String
    let environment: TerminalEnvironment
    let close: () -> Void
    @State private var pins: [TerminalPin] = []
    @State private var label = ""
    @State private var command = ""
    @State private var snapshot: String?
    @State private var failed = false
    @State private var blocks: [TerminalCommandBlock] = []
    @FocusState private var namingPin: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Commands").dockFont(.body, weight: .semibold)
                Spacer(minLength: 4)
                DockIconButton(icon: .x, label: "Return to terminal", action: returnToTerminal)
            }
            Text(verbatim: environment.title).dockFont(.metadata).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).help(environment.title)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if blocks.isEmpty {
                            DockEmptyState(
                                title: "No captured commands",
                                detail:
                                    "Run a repository check to see its exit code and duration. Typing stays in the shell.",
                                icon: .terminal
                            ) {
                                Button("Return to terminal", action: returnToTerminal).buttonStyle(.dockLink)
                            }
                        }
                        ForEach(blocks.reversed()) { block in
                            Divider()
                            TerminalReviewSummary(block: block) { value in
                                command = value
                                proxy.scrollTo("pin-editor", anchor: .center)
                                namingPin = true
                            }
                        }
                        localTools
                    }
                }
            }.frame(height: 360)
        }
        .frame(width: 380).dockPadding(12).dockMenuSurface()
        .onReceive(session.blockChanges.throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)) {
            blocks = session.blocks
        }
        .onAppear {
            blocks = session.blocks
            let selection = session.emulator.view.selection.getSelectedText()
            if TerminalPin.allowed(selection) { command = selection }
            snapshot = UserDefaults.standard.string(forKey: scope + ".snapshot")
            if let data = UserDefaults.standard.data(forKey: scope + ".pins"),
                let saved = try? JSONDecoder().decode([TerminalPin].self, from: data)
            {
                pins = saved.filter { TerminalPin.allowed($0.command) }
            }
        }
    }

    @ViewBuilder private var localTools: some View {
        Divider()
        Text("Local pins").dockFont(.body, weight: .semibold)
        ForEach(pins) { pin in
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: pin.label).dockFont(.body)
                    Text(verbatim: pin.command).dockFont(.machineMetadata)
                }
                Spacer()
                Button("Insert") { insert(pin) }.buttonStyle(.dockSecondary)
                DockIconButton(icon: .trash, label: "Remove \(pin.label)") {
                    pins.removeAll { $0.id == pin.id }
                    save()
                }
            }
        }
        HStack {
            TextField("Label", text: $label).textFieldStyle(DockGlassTextFieldStyle(compact: true))
                .focused($namingPin).accessibilityLabel("Pin label")
            DockMenu(outlined: true) {
                ForEach(TerminalPin.commands, id: \.self) { value in
                    DockMenuCheckRow(title: value, isSelected: command == value) { command = value }
                }
            } label: {
                Text(command.isEmpty ? "Command" : command)
            }
            Button("Pin") {
                pins.append(TerminalPin(id: UUID(), label: label, command: command))
                save()
                label = ""
            }.buttonStyle(.dockSecondary)
                .disabled(
                    !TerminalPin.allowed(command) || label.isEmpty || label.count > 40 || pins.count >= 16)
        }.id("pin-editor")
        Text(
            failed
                ? "Wait for an available shell."
                : "Insert adds text without Return. Only listed commands can be pinned."
        )
        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        Divider()
        Button("Save redacted snapshot") {
            let value = TerminalReviewIndex.snapshot(session.output)
            UserDefaults.standard.set(value, forKey: scope + ".snapshot")
            snapshot = value
        }.buttonStyle(.dockSecondary).disabled(session.output.isEmpty)
        if let snapshot {
            HStack {
                Text("Read-only · last 80 lines, content hidden").dockFont(.metadata)
                DockIconButton(icon: .trash, label: "Remove snapshot") {
                    UserDefaults.standard.removeObject(forKey: scope + ".snapshot")
                    self.snapshot = nil
                }
            }
            Text(verbatim: snapshot).dockFont(.machineMetadata)
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pins), forKey: scope + ".pins")
    }

    private func insert(_ pin: TerminalPin) {
        guard TerminalPin.allowed(pin.command), session.shellProcessID > 0, !session.hasForegroundJob,
            session.lastVerificationRun?.isComplete != false, session.state == .ready || session.state == .running
        else {
            failed = true
            return
        }
        session.sendInput(Array(pin.command.utf8)[...])
        returnToTerminal()
    }

    private func returnToTerminal() {
        close()
        let view = session.emulator.view
        view.window?.makeFirstResponder(view)
    }
}
