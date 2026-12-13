import AppKit
import SwiftUI

extension DockPopover {
    func handleDeepLink(_ request: DockPanelPresentation.DeepLinkRequest) {
        guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == request.visit else { return }
        switch request.result {
        case .ignored:
            return
        case .invalid:
            DockActionErrorCenter.shared.report("Invalid link", message: "This Herm link is invalid or incomplete.")
        case .route(.approvals):
            leaveIntegrations {
                guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == request.visit else { return }
                gatewayPageSelection = nil
                sessionNavNavigation.clearSelection()
                panelPresentation.deepLinkAttentionVisit = request.visit
                fullscreenSurface = .chatGrid
            }
        case .route(.session(let id)):
            Task { await openDeepLinkSession(id, visit: request.visit) }
        case .route(.kanban(let id)):
            Task { await openDeepLinkKanban(id, visit: request.visit) }
        case .route(.new(let projectID, let prompt)):
            Task { await openDeepLinkProject(projectID, prompt: prompt, visit: request.visit) }
        }
    }

    private func openDeepLinkProject(_ id: String, prompt: String, visit: UUID) async {
        let binding = controlCenter.clientBindingGeneration
        let profile = workspaceModel.profileScopeID
        let projectProfile = controlCenter.projectProfileID
        let client = ObjectIdentifier(workspaceModel.controlRPCClient)
        let generation = workspaceModel.sessionResumeGeneration
        let isCurrentRequest = {
            (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit
                && controlCenter.isCurrentClient(client, bindingGeneration: binding)
                && workspaceModel.profileScopeID == profile && controlCenter.projectProfileID == projectProfile
                && workspaceModel.isPopoverVisible
        }
        let current = {
            isCurrentRequest()
                && !workspaceModel.profileScopeUnavailable && !controlCenter.projectProfileScopeUnavailable
        }
        do {
            let path = try await controlCenter.projectDirectoryForDeepLink(id: id)
            guard current(), workspaceModel.sessionResumeGeneration == generation else { return }
            guard let path else {
                DockActionErrorCenter.shared.report(
                    "Project not found", message: "This project is not available in the current profile.")
                return
            }
            leaveIntegrations {
                guard current(), workspaceModel.sessionResumeGeneration == generation else { return }
                Task {
                    guard current(), workspaceModel.sessionResumeGeneration == generation else { return }
                    do {
                        let result = try await workspaceModel.startNewChat(
                            in: path, prefill: prompt, isCurrent: current)
                        guard current(), workspaceModel.sessionResumeGeneration == result.generation,
                            workspaceModel.sessionID == result.id,
                            let stableID = workspaceModel.navigationSessionID
                        else { return }
                        prepareWorkspaceNewConversation()
                        sessionNavNavigation.beginProjectChat(sessionID: result.id)
                        workspaceStore.attachProject(at: path, toSessionID: stableID)
                        workspaceModel.touchSession(sessionID: stableID, at: Date())
                        workspaceModel.loadSessions()
                        controlCenter.refreshProjectNavigation()
                        workspaceModel.requestComposerFocus()
                    } catch is CancellationError {
                        return
                    } catch DockModel.ProjectLinkError.recordingActive {
                        guard current() else { return }
                        DockActionErrorCenter.shared.report(
                            "Recording in progress", message: "Stop the voice recording before opening this link.")
                    } catch {
                        guard current() else { return }
                        DockActionErrorCenter.shared.report(
                            "Chat unavailable", message: "Herm could not start a new chat. Try again.")
                    }
                }
            }
        } catch {
            guard isCurrentRequest(), workspaceModel.sessionResumeGeneration == generation else { return }
            DockActionErrorCenter.shared.report(
                "Project unavailable", message: "Herm could not read this project. Try again.")
        }
    }

    private func openDeepLinkKanban(_ id: String, visit: UUID) async {
        let binding = controlCenter.clientBindingGeneration
        let profile = workspaceModel.profileScopeID
        let client = ObjectIdentifier(workspaceModel.controlRPCClient)
        do {
            guard let cli = controlCenter.cli else { throw HermesKanbanLinkInventory.Invalid() }
            let task = try await cli.kanbanLinkTask(id: id)
            guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit,
                controlCenter.isCurrentClient(client, bindingGeneration: binding),
                workspaceModel.profileScopeID == profile
            else { return }
            guard let task else {
                DockActionErrorCenter.shared.report(
                    "Task not found", message: "This task is not available in the current workspace.")
                return
            }
            leaveIntegrations {
                guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit,
                    controlCenter.isCurrentClient(client, bindingGeneration: binding),
                    workspaceModel.profileScopeID == profile
                else { return }
                gatewayPageSelection = nil
                groupedGatewayID = workspaceModel.gatewaySettings.id
                sessionNavNavigation.selectGlobal(.kanban)
                fullscreenGlobalTab = .kanban
                fullscreenSurface = .global
                inspectorScope = .global
                ensureInspectorPanelVisible()
                controlCenter.revealKanbanTask(task)
            }
        } catch is HermesKanbanLinkInventory.Ambiguous {
            guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit,
                controlCenter.isCurrentClient(client, bindingGeneration: binding),
                workspaceModel.profileScopeID == profile
            else { return }
            DockActionErrorCenter.shared.report("Task ambiguous", message: "More than one task has this ID.")
        } catch {
            guard (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit,
                controlCenter.isCurrentClient(client, bindingGeneration: binding),
                workspaceModel.profileScopeID == profile
            else { return }
            DockActionErrorCenter.shared.report(
                "Task unavailable", message: "Herm could not read this task. Try again.")
        }
    }

    private func openDeepLinkSession(_ id: String, visit: UUID) async {
        let navigationRevision = sessionNavNavigation.selection.revision
        let resumeGeneration = workspaceModel.sessionResumeGeneration
        let connection = workspaceModel.gateway?.connectionIdentity
        let client = workspaceModel.controlRPCClient
        let profile = workspaceModel.profileScopeID ?? "default"
        let current = {
            (NSApp.delegate as? HermDelegate)?.deepLinkVisit == visit
                && workspaceModel.isPopoverVisible
                && sessionNavNavigation.selection.revision == navigationRevision
                && workspaceModel.sessionResumeGeneration == resumeGeneration
                && workspaceModel.gateway?.connectionIdentity == connection
                && (workspaceModel.profileScopeID ?? "default") == profile
        }
        guard !workspaceModel.profileScopeUnavailable else {
            DockActionErrorCenter.shared.report(
                "Profile unavailable", message: "Select an available profile before opening this chat.")
            return
        }
        do {
            let session: HermesSession?
            do {
                session = try await HermesControlRPC(client: client)
                    .storedSessionDetail(id: id, profileID: profile, strict: true)
            } catch HermesGateway.GatewayError.httpError(404) {
                session = nil
            } catch HermesGateway.GatewayError.httpRefused(404, _) {
                session = nil
            }
            guard current() else { return }
            guard !workspaceModel.profileScopeUnavailable else {
                DockActionErrorCenter.shared.report(
                    "Profile unavailable", message: "Select an available profile before opening this chat.")
                return
            }
            guard let session else {
                DockActionErrorCenter.shared.report(
                    "Chat not found", message: "This chat is not available in the current profile.")
                return
            }
            leaveIntegrations {
                guard current(), !workspaceModel.profileScopeUnavailable else { return }
                let destination = QuickDestination(profileID: profile, sessionID: id, title: session.displayTitle)
                if let window = ConversationWindowStore.shared.window(for: destination) {
                    window.attachmentModel?.holdQueuedPromptsForExternalNavigation(sessionID: id, profileID: profile)
                    window.focus()
                } else {
                    fullscreenSurface = .conversation
                    sessionNavNavigation.selectSession(id)
                    openSessionInWorkspace(session, profileID: profile, fromExternalLink: true)
                }
            }
        } catch {
            guard current() else { return }
            if workspaceModel.profileScopeUnavailable {
                DockActionErrorCenter.shared.report(
                    "Profile unavailable", message: "Select an available profile before opening this chat.")
            } else {
                DockActionErrorCenter.shared.report(
                    "Chat unavailable", message: "Herm could not read this chat. Try again.")
            }
        }
    }
}
