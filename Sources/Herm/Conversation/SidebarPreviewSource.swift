import SwiftUI

extension EnvironmentValues {
    @Entry var hidesChatPreviews = false
    @Entry var sidebarPreview: SidebarPreviewSource? = nil
}

/// Compared by identity. A closure here is new on every sidebar update, which redrew every row.
struct SidebarPreviewSource: Equatable {
    let model: DockModel
    let gateways: GatewayWorkspaces

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.gateways === rhs.gateways
    }

    @MainActor func callAsFunction(_ gatewayID: String?, _ session: HermesSession, _ status: SidebarSessionStatus)
        -> SidebarResultPreview
    {
        guard let gatewayID else { return model.sidebarPreview(session, status: status) }
        guard let gateway = gateways.workspace(gatewayID), gateway.reachability == .connected else {
            return SidebarResultPreview()
        }
        return gateway.model.sidebarPreview(session, status: status)
    }
}

extension DockModel {
    /// Read only previously loaded data. Never open, resume or acknowledge a session on hover.
    func sidebarPreview(_ session: HermesSession, status: SidebarSessionStatus) -> SidebarResultPreview {
        let profile = session.profileID ?? profileScopeID ?? "default"
        let key = workspaceIdentity(profileID: profile, sessionID: session.id)
        let prompt = sessionAttention.first { owner, request in
            request.ownerProfileID == profile && rowSessionID(request.responseTarget?.sessionID ?? owner) == session.id
        }?.value
        let cached = sessionTranscriptCache.value(for: key)
        let reply = cached?.messages.last { message in
            message.role == .hermes && (message.hasBodyText || !message.attachmentURLs.isEmpty)
                && (message.timestamp >= (session.lastUpdatedAt ?? .distantPast)
                    || cached?.readCoverage?.updatedAt == session.lastUpdatedAt)
        }
        let text = reply.map { String($0.text.prefix(2048)) }
        let media = ArtifactService.mediaValues(text ?? session.preview).last
        let file =
            reply?.attachmentURLs.last?.lastPathComponent
            ?? media.map {
                URL(string: $0)?.lastPathComponent ?? URL(fileURLWithPath: $0).lastPathComponent
            }
        let reason: String?
        if let prompt, prompt.status == .needsClarification {
            reason = SessionPreviewPresentation.summary(HermesDiagnosticsService.safeSummary(prompt.summary))
        } else if status == .failed {
            reason =
                reply?.isError == true
                ? HermesDiagnosticsService.safeSummary(text ?? "") : "Failed · Open chat to review"
        } else {
            reason = prompt?.status.label ?? (status.requiresInput ? status.label : nil)
        }
        let result = reply?.isError == false ? SessionPreviewPresentation.summary(text) : nil
        return SidebarResultPreview(
            reason: reason, result: result ?? (status == .failed ? nil : session.displayPreview), artifact: file)
    }
}
