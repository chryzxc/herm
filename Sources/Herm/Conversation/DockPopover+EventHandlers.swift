import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func openRequestedAutomation() async {
        guard let id = controlCenter.requestedAutomationJobID else { return }
        let owner = controlCenter.requestedAutomationOwner
        let profile = owner?.profileID ?? "default"
        if owner != nil, (workspaceModel.profileScopeID ?? "default") != profile {
            await botMode.refreshNow(force: true)
            guard controlCenter.requestedAutomationJobID == id, controlCenter.requestedAutomationOwner == owner else {
                return
            }
            guard botMode.bots.contains(where: { $0.id == profile && !$0.isHidden }) else {
                controlCenter.automationNavigationError =
                    "The routine belongs to \(profile). Refresh the profile inventory or reopen its notch detail; Herm did not select another profile's routine."
                controlCenter.requestedAutomationJobID = nil
                controlCenter.requestedAutomationOwner = nil
                return
            }
            botMode.selectProfile(profile)
            handleProfileScopeChange(profile)
        }
        controlCenter.refresh()
        sessionNavNavigation.selectGlobal(.automations)
        fullscreenGlobalTab = .automations
        fullscreenSurface = .global
        controlCenter.requestedAutomationDidNavigate = true
    }

    func openRequestedRepositoryReview() {
        guard let request = controlCenter.requestedRepositoryReview, let id = request.sessionID,
            let path = request.projectPath, !model.isRestoringSession,
            model.currentSessionIDs.contains(id), model.workflowSession?.profileID == request.profileID
        else { return }
        controlCenter.requestedRepositoryReview = nil
        sessionNavNavigation.openSession(id)
        fullscreenSurface = .conversation
        inspectorScope = .session
        cachedSessionRepositoryPath = path
        selectSessionMode(.sourceControl)
        Task {
            await developerWorkflow.setActiveRepository(
                path: path, preferences: repositoryPreferences, control: controlCenter)
        }
    }

    func loadInitialModelConfiguration() {
        model.refreshRuntimeConfiguration()
        if model.sessionID == nil { model.refreshRuntimeModelOptions() }
        model.refreshDefaultReasoningVariant()
    }

    /// The shared mic follows voice state on its own (`DockModel.syncVoiceCapture`);
    /// this only handles the popover's local playback and fallback capture.
    func handleVoiceStateChange(_ state: HermesVoiceState) {
        if state == .interrupted {
            // The native gateway has accepted a spoken interruption. Stop
            // any fallback playback immediately before it resumes capture.
            voiceOutput.stop()
        }
        if case .localFallback = state {
            resumeVoiceConversationIfReady()
        }
    }

    /// Approvals and questions are spoken in voice mode and answered aloud.
    func handleVoicePromptChange(_ speech: String?) {
        guard sessionWorkspaceMode == .voice, !model.voiceState.isNativeConversationActive else { return }
        if let speech { speakLocalVoicePrompt(speech) }
    }

    func speakLocalVoicePrompt(_ speech: String) {
        speechInput.stopForAssistantSpeech()
        voiceOutput.speak(messageID: UUID(), text: speech)
    }

    func handleVoicePlaybackChange(_ isSpeaking: Bool) {
        guard !isSpeaking, !model.voiceState.isNativeConversationActive else { return }
        resumeVoiceConversationIfReady()
    }

    func handleSessionModeChange(previousMode: SessionWorkspaceMode, mode: SessionWorkspaceMode) {
        guard previousMode == .voice, mode != .voice else { return }
        isVoiceImmersive = false
        // Leaving voice mode must always release both fallback and native
        // voice capture, including a microphone that is still starting.
        releaseVoiceCapture()
    }

    func releaseVoiceCapture() {
        speechInput.stopForAssistantSpeech()
        voiceOutput.stop()
        model.stopVoiceConversation()
    }

    func handleRecordingChange(_ isRecording: Bool) {
        guard !isRecording, speechInput.errorMessage != nil else { return }
        sessionWorkspaceMode = .chat
    }

    func handleCompletedTranscript(_ transcript: String?) {
        guard sessionWorkspaceMode == .voice, model.voiceSessionID == model.sessionID else {
            speechInput.consumeCompletedTranscript()
            return
        }
        if sessionWorkspaceMode == .voice, model.voicePromptSpeech != nil, let transcript, !transcript.isEmpty {
            speechInput.consumeCompletedTranscript()
            if !model.answerVoicePrompt(transcript) { resumeVoiceConversationIfReady() }
            return
        }
        guard let transcript, !transcript.isEmpty, !model.isSending else { return }
        guard !voiceOutput.isSpeaking else {
            speechInput.consumeCompletedTranscript()
            return
        }
        model.draft = transcript
        speechInput.consumeCompletedTranscript()
        model.send()
    }

    func handleWorkspaceVisibilityChange(_ visible: Bool) {
        if isNarrowLayout { isNarrowControlVisible = visible }
        synchronizePanelLayout()
    }

    func handleCapabilitiesChange(_ capabilities: [CapabilityState]) {
        let available =
            capabilities.first { capability in
                capability.id == HermesFeatureIDs.ID.bots.rawValue
            }?.isAvailable == true
        botMode.setCapabilityAvailable(available)
        if available { botMode.refresh() }
    }

    func handleModelStatusChange(_ status: HermesStatus) {
        synchronizeWorkspace(status: status)
        // Picks up worktrees/branches the agent created during the turn.
        if status == .idle, let path = activeSessionRepositoryPath {
            let statusPreferences = StatusBarPreferences.shared
            let footerNeedsDetails =
                statusPreferences.isVisible(inFloatingPanel: !usesWindowChrome)
                && statusPreferences.needsRepositoryDetails
            let needsDetails =
                inspectorPanelIsVisible || sessionWorkspaceMode == .sourceControl
                || isSessionRailVisible || footerNeedsDetails
            Task {
                if needsDetails {
                    await developerWorkflow.refreshIfActive(
                        path: path, preferences: repositoryPreferences, control: controlCenter)
                } else {
                    await developerWorkflow.refreshRegistration(
                        path: path, preferences: repositoryPreferences, control: controlCenter)
                }
            }
        }
        guard case .localFallback = model.voiceState, model.voiceSessionID == model.sessionID,
            sessionWorkspaceMode == .voice,
            status == .idle,
            !model.voiceState.isNativeConversationActive
        else { return }
        if suppressNextVoiceResponse {
            suppressNextVoiceResponse = false
            resumeVoiceConversationIfReady()
            return
        }
        let response = model.messages.last { message in
            message.role == .hermes
        }
        let responseText = response?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !responseText.isEmpty, let response else {
            resumeVoiceConversationIfReady()
            return
        }
        speechInput.stopForAssistantSpeech()
        voiceOutput.speak(messageID: response.id, text: response.text)
    }

    func handleSessionIDChange(oldValue: String?, newValue: String?) {
        if pendingIssueChatInsets, oldValue == nil, let newValue {
            issueChatInsetSessionID = newValue
            pendingIssueChatInsets = false
        }
        DebugLog.writeDiagnostic(
            "session.switch old=\(oldValue ?? "nil") new=\(newValue ?? "nil") title=\(model.currentSessionTitle ?? "nil") cachedProject=\(cachedProjectName ?? "nil") cachedRepo=\(cachedSessionRepositoryPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "nil")"
        )
        synchronizeWorkspace()
        controlCenter.focus(sessionID: newValue)
        sessionNavNavigation.synchronizeActiveSession(model.navigationSessionID)
        synchronizePanelLayout()

        guard oldValue != newValue else { return }
        if oldValue != nil {
            speechInput.reset()
            releaseVoiceCapture()
            if sessionWorkspaceMode == .voice { sessionWorkspaceMode = .chat }
        }
        let title = model.currentSessionTitle
        let previousTitle = lastSessionTitleAtIdentityChange
        let titleChanged = previousTitle != nil && title != previousTitle
        lastSessionTitleAtIdentityChange = title
        guard newValue == nil || titleChanged else { return }
        cachedProjectName = nil
        cachedSessionRepositoryPath = nil
        refreshCachedProjectName()
        cacheSessionRepositoryPath()
    }

    func handleProjectMembershipChange() {
        DebugLog.writeDiagnostic(
            "session.membership_changed session=\(model.sessionID ?? "nil") project=\(contextProjectName ?? "nil") cachedProject=\(cachedProjectName ?? "nil")"
        )
        refreshCachedProjectName()
        cacheSessionRepositoryPath()
        synchronizeSessionMetadataFromControlCenter()
    }

    func handleSessionMetadataChange() {
        synchronizeSessionMetadataFromControlCenter()
    }

    func clearSessionSurfaceSelections() {
        sourceControlRequestID = UUID()
        explorerSelection = nil
        selectedChange = nil
        selectedChangeDiff = nil
        isLoadingChangeDiff = false
    }

    func handleWorkspaceChange() {
        synchronizeWorkspace()
    }

    func configureWorkspaceOnAppear() {
        synchronizePanelLayout()
        synchronizeWorkspace()
        sessionNavNavigation.synchronizeActiveSession(model.navigationSessionID)
        chatContextRouter.selectConversation = { [weak sessionPanes, weak workspaceModel] session in
            guard let sessionPanes, let workspaceModel else { return nil }
            // The destination is revealed in Chats, not in the parked Bots layout.
            sessionPanes.showLayout(bots: false)
            if let session,
                sessionPanes.focusOpenSession(
                    session.id, profileID: session.profileID ?? workspaceModel.profileScopeID)
            {
                return sessionPanes.focusedProjection ?? workspaceModel
            }
            sessionPanes.focusWorkspaceConversation()
            return workspaceModel
        }
        controlCenter.bind(to: workspaceModel)
        // The session Activity child can mount before this root lifecycle hook.
        // Reissue its durable, read-only projection after binding so an early
        // unbound attempt cannot leave the visible session permanently empty.
        controlCenter.refreshSessionKanban(for: model.kanbanSessionID)
        botMode.setCapabilityAvailable(controlCenter.capabilityAvailable(HermesFeatureIDs.ID.bots.rawValue))
        agentUpdateService.checkForUpdates()
        if !presentsStartup || workspaceModel.workspaceStartup.phase != .waitingForGateway {
            Task { await refreshWorkspaceProfile() }
        }
        // Seed the project name cache immediately after bind so the label is
        // visible from the first render if membership data is already loaded.
        refreshCachedProjectName()
    }

    func refreshWorkspaceProfile() async {
        await botMode.refreshNow(force: true) { profileID in
            // An unavailable roster during local startup cannot resolve the saved profile.
            guard !presentsStartup || workspaceModel.workspaceStartup.phase != .waitingForGateway else { return }
            handleProfileScopeChange(profileID)
            workspaceModel.restoreLatestSessionIfNeeded()
            if presentsStartup { workspaceModel.loadInitialWorkspaceSessions() }
            controlCenter.refresh()
        }
    }
}
