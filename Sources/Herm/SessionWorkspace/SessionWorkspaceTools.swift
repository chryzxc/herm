import AppKit
import Combine
import SwiftUI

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

    init(
        projectPath: String?, recipes: [VerificationRecipe], repositoryID: String?, repositoryFingerprint: String?,
        workspaceKey: String = "local", workspaceOwner: String? = nil, discoveryActive: Bool = true,
        backend: GatewayConnectionSettings = GatewayConnectionStore.backendSettings, conversation: DockModel? = nil
    ) {
        self.discoveryActive = discoveryActive
        self.projectPath = projectPath
        self.recipes = recipes
        self.repositoryID = repositoryID
        self.repositoryFingerprint = repositoryFingerprint
        self.backend = backend
        self.conversation = conversation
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
            if let run = terminal.lastVerificationRun {
                verificationRunBanner(run)
            }

            pane(terminal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dockPadding(.top, 8)

        }
        .background(Color.dockCanvas)
        .task(id: hostVisible ? terminal.id : nil) {
            guard hostVisible, !Task.isCancelled else { return }
            if terminal.workingDirectory == nil { terminal.start(directory: directory) }
        }
    }
    private func pane(_ session: LocalTerminalSession) -> some View {
        SessionTerminalCanvas(session: session) { excerpt, start, end in
            let bytes = Array(excerpt.utf8.prefix(32 * 1024))
            let content = String(decoding: bytes, as: UTF8.self)
            let label = "Terminal lines \(start)–\(end)"
            (conversation ?? contextRouter?.model)?.attachedContexts.append(
                ChatContext(
                    id: UUID().uuidString, title: label,
                    body:
                        "\(label) (\(session.workingDirectory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Home"))\n```\n\(content)\n```"
                        + (bytes.count < excerpt.utf8.count ? "\nExcerpt truncated at 32 KiB." : "")))
        }.id(session.id)
    }

    private var terminalControls: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(directory.isEmpty ? "Remote home" : URL(fileURLWithPath: directory).lastPathComponent)
                .dockFont(.body)
                .foregroundStyle(Color.dockMetadataText)
                .lineLimit(1)
                .help(directory)
            if case .failed(let error) = terminal.state {
                Text(error).dockFont(.body).foregroundStyle(Color.dockWarning)
                Button("Retry") { terminal.start(directory: directory) }.buttonStyle(.dockCompact)
            }
            if terminal.state == .closed || terminal.state == .exited {
                Button("Restart") { terminal.start(directory: directory) }
                    .buttonStyle(.dockCompact)
            }
            Spacer(minLength: 8)

            if !recipes.isEmpty {
                DockMenu {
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
                    Label("Run check", icon: .sealCheck)
                        .dockFont(.metadata, weight: .semibold)
                }
                .foregroundStyle(Color.dockAccent)
                .help("Run verified repository check")
                .accessibilityLabel("Run verified repository check")
                .accessibilityIdentifier(WorkflowAccessibilityIdentifier.terminalRunVerification)
                .disabled(terminal.state != .ready)
            }

            HStack(spacing: 4) {
                if backend.mode == .local {
                    LocalServersMenu(processIDs: terminalTabs.sessions.map(\.shellProcessID), active: discoveryActive)
                }
                DockMenu {
                    Button("Clear output", icon: .eraser) { terminal.clear() }
                    Button("Interrupt", icon: .stop, action: terminal.interrupt).disabled(!canInterrupt)
                    Button("Restart shell", icon: .arrowClockwise) { terminal.start(directory: directory) }
                } label: {
                    DockIcon(.dotsThreeVertical).frame(width: 32, height: 32)
                }
                .accessibilityLabel("Terminal options")
            }
        }
        .dockPadding(.horizontal, 14)
        .frame(height: 44)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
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
                .buttonStyle(.dockCompact)
                .foregroundStyle(Color.dockAccent)
                .accessibilityLabel("Rerun \(recipe.title)")
            }
        }
        .dockPadding(.horizontal, 14)
        .dockPadding(.vertical, 5)
        .accessibilityLabel(accessibilityLabel)
    }
}
