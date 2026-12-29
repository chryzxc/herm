import AppKit
import Combine
import SwiftUI

struct TerminalMenuActions {
    var openRepository: (() -> Void)?
    var openLink: ((URL) -> Void)?
    var commands: () -> [WorkspaceAction] = { [] }
}

private struct SavedTerminalCommands: View {
    let commands: () -> [WorkspaceAction]

    var body: some View {
        let items = commands()
        if !items.isEmpty {
            DockMenu("Copy saved command", icon: .copy) {
                ForEach(items) { item in
                    Button(item.title, icon: .terminal) {
                        guard commands().contains(item) else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.value, forType: .string)
                    }
                    .help("Copy this command without running it.")
                }
            }
            .help("Copy a terminal command from Workspace actions without running it.")
            Divider()
        }
    }
}

struct SessionTerminalView: View {
    var discoveryActive = true
    let projectPath: String?
    let recipes: [VerificationRecipe]
    let repositoryID: String?
    let repositoryFingerprint: String?
    let backend: GatewayConnectionSettings
    let conversation: DockModel?
    @ObservedObject private var terminalTabs: TerminalTabStore
    @Environment(\.chatContextRouter) private var contextRouter
    @Environment(\.dockHostVisible) private var hostVisible
    private let menuActions: TerminalMenuActions
    @State private var finding = false
    @State private var errors = false
    @State private var shelf = false
    @State private var comparing = false

    init(
        projectPath: String?, recipes: [VerificationRecipe], repositoryID: String?, repositoryFingerprint: String?,
        workspaceKey: String = "local", workspaceOwner: String? = nil, discoveryActive: Bool = true,
        backend: GatewayConnectionSettings = GatewayConnectionStore.backendSettings, conversation: DockModel? = nil,
        menuActions: TerminalMenuActions = .init()
    ) {
        self.discoveryActive = discoveryActive
        self.projectPath = projectPath
        self.recipes = recipes
        self.repositoryID = repositoryID
        self.repositoryFingerprint = repositoryFingerprint
        self.backend = backend
        self.conversation = conversation
        self.menuActions = menuActions
        self.terminalTabs = TerminalWorkspaceStore.shared.workspace(
            key: workspaceKey + ":" + (projectPath ?? "home"), owner: workspaceOwner, backend: backend)
    }

    private var directory: String {
        projectPath ?? (backend.mode == .ssh ? "" : FileManager.default.homeDirectoryForCurrentUser.path)
    }

    private var terminal: LocalTerminalSession { terminalTabs.selected }

    private var canInterrupt: Bool {
        if case .running = terminal.state { return true }
        if case .interrupting = terminal.state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            terminalControls
            if finding {
                TerminalReviewBar(
                    canvas: terminal.emulator.view, output: { (terminal.output, terminal.outputOffset) },
                    errors: $errors, close: { finding = false }
                ).id(terminal.id)
            }
            if let run = terminal.lastVerificationRun {
                verificationRunBanner(run)
            }

            pane(terminal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dockPadding(.top, 8)

        }
        .background(Color.dockCanvas)
        .onChange(of: terminal.id) {
            finding = false
            shelf = false
            comparing = false
        }
        .task(id: hostVisible ? terminal.id : nil) {
            guard hostVisible, !Task.isCancelled else { return }
            if terminal.workingDirectory == nil { terminal.start(directory: directory) }
            terminal.environmentSummary = environment
        }
        .onChange(of: conversation?.sessionWorkspace) { terminal.environmentSummary = environment }
    }
    private func pane(_ session: LocalTerminalSession) -> some View {
        SessionTerminalCanvas(
            terminalView: session.emulator.view, conversation: conversation ?? contextRouter?.model,
            sessionOwner: terminalTabs.owner, directory: session.workingDirectory,
            openLink: backend.mode == .local ? menuActions.openLink : nil
        )
        .id(session.id)
    }

    private var terminalControls: some View {
        HStack(spacing: DockSpacing.control) {
            VStack(alignment: .leading, spacing: 2) {
                Text(directory.isEmpty ? "Remote home" : URL(fileURLWithPath: directory).lastPathComponent)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(directory)
                if case .failed(let error) = terminal.state {
                    Text(error).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        .lineLimit(1).help(error)
                } else if terminal.restoredLayout {
                    Text("New shell").dockFont(.metadata).help("Layout restored. No commands replayed.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .failed = terminal.state {
                Button("Retry") { terminal.start(directory: directory) }.buttonStyle(.dockSecondary)
            } else if terminal.state == .closed || terminal.state == .exited {
                Button("Restart") { terminal.start(directory: directory) }
                    .buttonStyle(.dockSecondary)
            }

            if !recipes.isEmpty {
                DockMenu(outlined: true) {
                    ForEach(recipes) { recipe in
                        Button(recipe.title, icon: .play) {
                            guard let repositoryID, let repositoryFingerprint else { return }
                            terminal.runVerification(
                                recipe, repositoryID: repositoryID, repositoryFingerprint: repositoryFingerprint)
                        }
                        Button("Copy \(recipe.title.lowercased()) command", icon: .copy) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(recipe.command, forType: .string)
                        }
                    }
                } label: {
                    Text("Run check").lineLimit(1)
                }
                .help("Run verified repository check")
                .accessibilityLabel("Run verified repository check")
                .accessibilityIdentifier(WorkflowAccessibilityIdentifier.terminalRunVerification)
                .disabled(terminal.state != .ready)
            }

            DockToolGroup {
                DockIconButton(icon: .magnifyingGlass, label: "Find in terminal output") {
                    errors = false
                    finding = true
                }.keyboardShortcut("f", modifiers: .command)
                if backend.mode == .local {
                    LocalServersMenu(
                        processIDs: [terminal.shellProcessID], active: discoveryActive,
                        focusTerminal: {
                            let view = terminal.emulator.view
                            view.window?.makeFirstResponder(view)
                        }, openRepository: menuActions.openRepository, openPreview: menuActions.openLink)
                }
                DockMenu {
                    Button("Find error lines", icon: .warning) {
                        errors = true
                        finding = true
                    }
                    Button("Commands and snapshot", icon: .terminal) { shelf = true }
                    Button("Compare environments", icon: .devices) { comparing = true }
                    if backend.mode == .local { SavedTerminalCommands(commands: menuActions.commands) }
                    Button("Clear output", icon: .eraser) { terminal.clear() }
                    Button("Interrupt", icon: .stop, action: terminal.interrupt).disabled(!canInterrupt)
                    Button("Restart shell", icon: .arrowClockwise) { terminal.start(directory: directory) }
                } label: {
                    DockIconButtonLabel(icon: .dotsThreeVertical, hasBackground: false)
                }
                .help("Terminal options")
                .accessibilityLabel("Terminal options")
            }
            .dockPopover(isPresented: $shelf, arrowEdge: .bottom) {
                if let scope = terminalTabs.reviewKey {
                    TerminalShelf(session: terminal, scope: scope, environment: environment, close: { shelf = false })
                }
            }
            .dockPopover(isPresented: $comparing, arrowEdge: .bottom) {
                TerminalEnvironmentComparison(current: environment)
            }
        }
        .frame(minHeight: DockControlMetrics.hitTarget)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private var environment: TerminalEnvironment {
        TerminalEnvironment(
            settings: backend, directory: terminal.workingDirectory ?? directory,
            workspace: conversation?.sessionWorkspace)
    }

    private func verificationRunBanner(_ run: VerificationRun) -> some View {
        let title: String
        let accessibilityLabel: String
        if let code = run.exitCode {
            title = "\(run.command) · EXIT \(code)\(run.durationLabel.map { " · \($0)" } ?? "")"
            accessibilityLabel = "Verification completed with exit code \(code)"
        } else if run.isComplete {
            title = run.outputSummary ?? "Check ended without an exit code."
            accessibilityLabel = title
        } else {
            title = "Running \(run.command)…"
            accessibilityLabel = "Verification running"
        }
        return HStack(spacing: 8) {
            Text(title)
                .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                .foregroundStyle(run.isComplete && run.exitCode == 0 ? Color.dockSuccess : Color.dockWarning)
                .lineLimit(1)
            if let recipe = recipes.first(where: { $0.id == run.recipeID }), run.isComplete {
                Button("Rerun") {
                    guard let repositoryID, let repositoryFingerprint else { return }
                    terminal.runVerification(
                        recipe, repositoryID: repositoryID, repositoryFingerprint: repositoryFingerprint)
                }
                .buttonStyle(.dockSecondary)
                .accessibilityLabel("Rerun \(recipe.title)")
            }
        }
        .dockPadding(.vertical, DockSpacing.tight)
        .accessibilityLabel(accessibilityLabel)
    }
}
