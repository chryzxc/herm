import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    private var slashCatalogScope: SessionComposerDraft.Key {
        .init(profileID: sessionProfileID ?? profileScopeID, sessionID: sessionID)
    }

    func loadSlashCatalogIfNeeded() async {
        let owner = slashCatalogScope
        let generation = sessionResumeGeneration
        guard slashCatalogOwner != owner else { return }
        var params = scopedSessionParams([:])
        if let sessionID = owner.sessionID { params["session_id"] = sessionID }
        guard
            let catalog = try? await sessionRPCClient.request(
                HermesFeatureIDs.ID.commandsCatalog.rawValue, params: params),
            !Task.isCancelled, sessionResumeGeneration == generation, slashCatalogScope == owner
        else { return }
        let commands = catalog["commands"] as? [String: [String: Any]] ?? [:]
        slashCommandDispositions = commands.compactMapValues { $0["desktop"] as? String }
            .reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
        slashCatalogOwner = owner
    }

    func isSlashCommandHidden(_ command: String) -> Bool {
        (slashCatalogOwner == slashCatalogScope && slashCommandDispositions[command] != nil)
            || ComposerCompletion.terminalOnlyCommands.contains(command)
    }

    func slashDispositions(forProfile profile: String) async -> [String: String] {
        if let cached = profileSlashDispositions[profile] { return cached }
        guard
            let catalog = try? await sessionRPCClient.request(
                HermesFeatureIDs.ID.commandsCatalog.rawValue, params: ["profile": profile])
        else { return [:] }
        let commands = catalog["commands"] as? [String: [String: Any]] ?? [:]
        let result = commands.compactMapValues { $0["desktop"] as? String }
            .reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        profileSlashDispositions[profile] = result
        return result
    }

    /// `profile` scopes completions to another bot (the forward box); the open
    /// session belongs to a different profile, so it is left out of the params.
    func composerCompletions(
        for trigger: ComposerCompletionTrigger, bots: [ComposerCompletionItem], profile: String? = nil
    ) async -> ComposerCompletion.Result {
        let owner = slashCatalogScope
        let generation = sessionResumeGeneration
        let project = profile == nil && owner.sessionID == nil ? newSessionProjectPath : nil
        func isCurrent() -> Bool {
            !Task.isCancelled
                && (profile != nil
                    || (sessionResumeGeneration == generation
                        && slashCatalogScope == owner && (owner.sessionID != nil || newSessionProjectPath == project)))
        }
        do {
            try await sessionRPCClient.connect()
            guard isCurrent() else { return .init() }
            var params = scopedSessionParams([:], profileID: profile)
            if profile == nil, let sessionID {
                params["session_id"] = sessionID
            }
            switch trigger {
            case .slash(let text):
                params["text"] = text
                if let profile {
                    let dispositions = await slashDispositions(forProfile: profile)
                    let payload = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.completeSlash.rawValue, params: params)
                    guard isCurrent() else { return .init() }
                    return ComposerCompletion.slashResult(
                        from: payload,
                        hidden: { dispositions[$0] != nil || ComposerCompletion.terminalOnlyCommands.contains($0) })
                }
                // The catalog only filters rows, so fetch it alongside the completion.
                async let catalog: Void = loadSlashCatalogIfNeeded()
                let payload = try await completeComposerSlash(params, project: project)
                await catalog
                guard isCurrent() else { return .init() }
                return ComposerCompletion.slashResult(from: payload, hidden: isSlashCommandHidden)
            case .skill(let token):
                params["text"] = token
                let payload = try await completeComposerSlash(params, project: project)
                guard isCurrent() else { return .init() }
                var result = ComposerCompletion.slashResult(from: payload) { _ in false }
                result.items.removeAll { $0.group != "Skills" }
                return result
            case .mention(let word):
                params["word"] = word
                if let project, !project.isEmpty { params["cwd"] = project }
                let payload = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.completePath.rawValue, params: params)
                guard isCurrent() else { return .init() }
                return ComposerCompletion.mentionResult(from: payload, bots: bots)
            }
        } catch {
            return ComposerCompletion.Result(items: bots)
        }
    }

    private func completeComposerSlash(_ params: [String: Any], project: String?) async throws -> [String: Any] {
        let method = HermesFeatureIDs.ID.completeSlash.rawValue
        if let project, !project.isEmpty {
            var projectParams = params
            projectParams["cwd"] = project
            do {
                return try await sessionRPCClient.request(method, params: projectParams)
            } catch let error as NSError
                where error.userInfo["HermesReason"] as? String == "invalid_params"
                || error.userInfo["HermesRPCCode"] as? Int == -32602
            {
                // The shared gateway accepts a workspace only through a session ID.
                try Task.checkCancellation()
            }
        }
        return try await sessionRPCClient.request(method, params: params)
    }

    /// Mirrors Hermes desktop's slash dispatcher: a few client-owned actions,
    /// then `slash.exec`, falling back to `command.dispatch` for skills,
    /// bundles, quick commands and prompt builtins.
    func runSlashCommand(_ command: ComposerSlashCommand, echo: String) {
        guard sessionActionsReady else { return }
        let key = "/\(command.name)"
        switch command.name {
        case "new", "reset":
            let picked = sessionID == nil && newSessionProjectWasPicked
            newChat(projectPath: sessionID.flatMap { createdSessionProjectPaths[$0] } ?? newSessionProjectPath)
            newSessionProjectWasPicked = picked
            return
        case "stop":
            _ = stop()
            return
        case "resume":
            let query = command.arg.lowercased()
            guard !query.isEmpty,
                let session = sessions.first(where: { $0.id == command.arg || $0.title.lowercased() == query })
                    ?? sessions.first(where: { $0.id.hasPrefix(command.arg) || $0.title.lowercased().contains(query) })
            else {
                messages.append(ChatMessage(role: .user, text: echo))
                messages.append(
                    ChatMessage(
                        role: .hermes,
                        text: command.arg.isEmpty
                            ? "Pick a session from the sidebar, or type `/resume <title>`."
                            : "No session matches “\(command.arg)”.", isError: !command.arg.isEmpty))
                return
            }
            resumeSession(session)
            return
        default:
            break
        }

        messages.append(ChatMessage(role: .user, text: echo))
        if command.name == "model" {
            // Desktop opens its picker here (`desktop="hidden"` in the catalog); Herm matches the arg.
            // ponytail: `--global` is ignored, the pick is session-scoped like Herm's model menu.
            let query = command.arg.split(separator: " ").filter { !$0.hasPrefix("--") }.joined(separator: " ")
                .lowercased()
            guard !query.isEmpty else {
                messages.append(
                    ChatMessage(
                        role: .hermes,
                        text:
                            "Model: \(sessionModelValue ?? "Hermes default"). Type `/model <name>` or use the model menu."
                    ))
                return
            }
            guard
                let option = runtimeModelOptions.first(where: { $0.model.lowercased() == query })
                    ?? runtimeModelOptions.first(where: { $0.displayName.lowercased().contains(query) })
            else {
                messages.append(
                    ChatMessage(
                        role: .hermes,
                        text: "No model matches “\(query)”. Open the model menu to see what’s available.", isError: true
                    ))
                return
            }
            updateSessionModel(option)
            messages.append(ChatMessage(role: .hermes, text: "Switched to \(option.displayName)."))
            return
        }
        if isSlashCommandHidden(key) {
            let reason = slashCommandDispositions[key] ?? "terminal"
            messages.append(
                ChatMessage(role: .hermes, text: "`\(key)` isn’t available in Herm (\(reason)-only).", isError: true))
            return
        }

        let generation = sessionResumeGeneration
        let isFreshChat = sessionID == nil
        isSending = true
        Task {
            defer { if self.sessionResumeGeneration == generation, self.status != .working { self.isSending = false } }
            do {
                try await sessionRPCClient.connect()
                guard self.sessionResumeGeneration == generation else { return }
                let sessionID = try await createAuthorizedSession(source: HermesFeatureIDs.sessionSource)
                guard self.sessionResumeGeneration == generation else { return }
                let sessionParams = scopedSessionParams(["session_id": sessionID])
                switch command.name {
                case "compress", "compact":
                    // Hydrate the selected profile's session before issuing the mutation.
                    _ = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.approvalPending.rawValue, params: sessionParams)
                    try Task.checkCancellation()
                    guard self.sessionResumeGeneration == generation, self.sessionID == sessionID else { return }
                    // A lost response does not prove the backend stopped; clear only the
                    // progress owned by this session and explain uncertainty on failure.
                    var pending = false
                    defer {
                        if !pending, self.sessionResumeGeneration == generation, self.compactingSessionID == sessionID {
                            self.compactingSessionID = nil
                        }
                    }
                    @MainActor func appendCompactionOutput(_ text: String, isError: Bool = false) {
                        guard sessionResumeGeneration == generation, self.sessionID == sessionID else { return }
                        messages.append(ChatMessage(role: .hermes, text: text, isError: isError))
                    }
                    do {
                        let result = try await interruptRPC.compress(
                            sessionID: sessionID, focusTopic: command.arg,
                            profileID: sessionParams["profile"] as? String)
                        switch result["status"] as? String {
                        case "compressed":
                            appendCompactionOutput("Context compressed.")
                        case "pending":
                            pending = true
                            appendCompactionOutput("Compaction is still running in the background.")
                        case "aborted":
                            let message = Self.safeUserDiagnostic(result["message"] as? String ?? "")
                            appendCompactionOutput(
                                message.isEmpty ? "Compaction was aborted." : message, isError: true)
                        case "noop":
                            appendCompactionOutput("No changes from compression.")
                        default:
                            let message = Self.safeUserDiagnostic(result["message"] as? String ?? "")
                            appendCompactionOutput(
                                message.isEmpty ? "Compaction completion could not be confirmed." : message,
                                isError: true)
                        }
                    } catch {
                        let reason = (error as NSError).userInfo["HermesReason"] as? String
                        if let reason, ["session_busy", "revision_conflict", "stale_generation"].contains(reason) {
                            appendCompactionOutput(
                                "Compaction was refused: \(Self.safeUserDiagnostic(error.localizedDescription))",
                                isError: true)
                        } else {
                            appendCompactionOutput(
                                "`\(key)` could not confirm completion: \(Self.safeUserDiagnostic(error.localizedDescription)). "
                                    + "Compaction may still be running in Hermes.",
                                isError: true)
                        }
                    }
                case "title" where !command.arg.isEmpty:
                    observedAutomaticTitle = nil
                    _ = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionTitle.rawValue,
                        params: scopedSessionParams(["session_id": sessionID, "title": command.arg])
                    )
                    currentSessionTitle = command.arg
                    loadSessions()
                    appendSlashOutput("Renamed to “\(command.arg)”.", generation: generation)
                case "btw", "bg", "background":
                    guard !command.arg.isEmpty else {
                        appendSlashOutput("Usage: `\(key) <prompt>`", generation: generation, isError: true)
                        return
                    }
                    let isBtw = command.name == "btw"
                    let result = try await sessionRPCClient.request(
                        (isBtw ? HermesFeatureIDs.ID.promptBtw : .promptBackground).rawValue,
                        params: sessionParams.merging(["text": command.arg]) { _, text in text }
                    )
                    guard let taskID = result["task_id"] as? String, !taskID.isEmpty else {
                        appendSlashOutput("Hermes did not return a task ID.", generation: generation, isError: true)
                        return
                    }
                    slashSideTaskIDs.insert(taskID)
                    if !isBtw { registerBackgroundTask(id: taskID, prompt: command.arg, parentSessionID: sessionID) }
                    appendSlashOutput(
                        isBtw ? "Asking on the side…" : "Started in the background.", generation: generation)
                default:
                    if isFreshChat {
                        try await waitForSlashSession(sessionParams)
                        try Task.checkCancellation()
                        guard self.sessionResumeGeneration == generation else { return }
                    }
                    try await execSlashCommand(command, sessionID: sessionID, generation: generation)
                }
            } catch {
                appendSlashOutput(
                    "`\(key)` failed: \(Self.safeUserDiagnostic(error.localizedDescription))", generation: generation,
                    isError: true)
            }
        }
    }

    func waitForSlashSession(_ params: [String: Any]) async throws {
        // TUI process.list waits for the agent build. Older gateways may expose only approval.pending.
        do {
            _ = try await sessionRPCClient.request(HermesFeatureIDs.ID.processList.rawValue, params: params)
        } catch let error as NSError where error.userInfo["HermesRPCCode"] as? Int == -32601 {
            try Task.checkCancellation()
            _ = try await sessionRPCClient.request(HermesFeatureIDs.ID.approvalPending.rawValue, params: params)
        }
    }

    func slashCommandResult(
        _ command: ComposerSlashCommand, sessionParams: [String: Any], isCurrent: () -> Bool = { true }
    ) async throws -> [String: Any] {
        do {
            let line = command.arg.isEmpty ? command.name : "\(command.name) \(command.arg)"
            return try await sessionRPCClient.request(
                HermesFeatureIDs.ID.slashExec.rawValue,
                params: sessionParams.merging(["command": line]) { _, command in command }
            )
        } catch let error as NSError
            where error.userInfo["HermesRPCCode"] as? Int == -32601
            || (error.userInfo["HermesRPCCode"] as? Int == 4018
                && (error.localizedDescription.hasPrefix("skill command: use command.dispatch for /")
                    || error.localizedDescription.contains("use command.dispatch for /backup snapshot restore")))
        {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            // A command may already have run when a request fails. Fall back only on an explicit handoff.
            return try await sessionRPCClient.request(
                HermesFeatureIDs.ID.commandDispatch.rawValue,
                params: sessionParams.merging(["name": command.name, "arg": command.arg]) { _, arg in arg }
            )
        }
    }

    func execSlashCommand(_ command: ComposerSlashCommand, sessionID: String, generation: Int) async throws {
        let sessionParams = scopedSessionParams(["session_id": sessionID])
        let payload = try await slashCommandResult(command, sessionParams: sessionParams) {
            self.sessionResumeGeneration == generation
        }
        guard self.sessionResumeGeneration == generation else { return }

        let message = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let notice = (payload["notice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !notice.isEmpty
        {
            appendSlashOutput(notice, generation: generation)
        }
        switch payload["type"] as? String {
        case "alias":
            let target = (payload["target"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let aliased = ComposerSlashCommand("/\(target) \(command.arg)"), aliased.name != command.name {
                try await execSlashCommand(aliased, sessionID: sessionID, generation: generation)
            }
        case "prefill":
            if !message.isEmpty { draft = message }
        case "send", "skill":
            guard !message.isEmpty else {
                appendSlashOutput("`/\(command.name)`: empty message", generation: generation, isError: true)
                return
            }
            // The expanded skill body is model-facing; the transcript keeps the typed command.
            status = .working
            isSending = true
            _ = try await sessionRPCClient.request(
                HermesFeatureIDs.ID.promptSubmit.rawValue,
                params: sessionParams.merging(["text": message]) { _, text in text }
            )
        default:
            let output = (payload["output"] as? String) ?? "(no output)"
            let warning = (payload["warning"] as? String).map { "warning: \($0)\n" } ?? ""
            appendSlashOutput(warning + output, generation: generation)
            if ["reasoning", "model"].contains(command.name), self.sessionID == sessionID {
                refreshSessionModelOptions(keepingCatalog: true)
                refreshSessionReasoningVariant()
            }
        }
    }

    func appendSlashOutput(_ text: String, generation: Int, isError: Bool = false) {
        guard sessionResumeGeneration == generation else { return }
        if isError, status == .working {
            status = .idle
            isSending = false
        }
        messages.append(ChatMessage(role: .hermes, text: text, isError: isError))
    }

    /// Moves through the user prompts already present in the active session.
    /// Down past the newest prompt restores the draft that was present before
    /// history navigation began.
    func navigateComposerHistory(direction: Int) -> Bool {
        composer.navigate(direction: direction, history: userPromptHistory)
    }

    var recallableMessages: [ChatMessage] {
        messages.filter {
            $0.role == .user
                && (!$0.recallText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || $0.hasImages || !$0.attachmentURLs.isEmpty || $0.recall != nil)
        }
    }

    var userPromptHistory: [String] { recallableMessages.map(\.recallText) }
}
