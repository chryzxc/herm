import Foundation

enum ChatDraftSearch: String {
    case draft = "Has draft"
    case paused = "Queue paused"

    @MainActor func matches(in model: DockModel, panes: SessionPaneStore) -> Set<ProfileScopedID> {
        var result = Set<ProfileScopedID>()
        func include(_ profile: String?, _ id: String?) {
            guard let id else { return }
            result.insert(ProfileScopedID(profileID: profile ?? "default", resourceID: id))
        }
        if self == .draft {
            for record in QuickDraftStore.shared.records
            where record.savedName == nil && record.delivery == .editing
                && record.destination.gatewayID == model.secondaryGatewaySettings?.id
                && (ComposerLayout.hasSendableText(record.text) || !record.files.isEmpty || !record.sources.isEmpty
                    || record.contexts?.isEmpty == false)
            {
                include(record.destination.profileID, record.destination.sessionID)
            }
        }
        for owner in [model] + panes.panels.compactMap({ $0.chat.conversation }) {
            guard owner.secondaryGatewaySettings?.id == model.secondaryGatewaySettings?.id else { continue }
            switch self {
            case .paused:
                for item in owner.queuedPrompts where item.isLocallyPaused { include(item.profileID, item.sessionID) }
            case .draft:
                for (key, draft) in owner.composerDrafts where key != owner.composerDraftKey && draft.hasUnsentContent {
                    include(key.profileID, key.sessionID)
                }
                if ComposerLayout.hasSendableText(owner.draft) || !owner.pendingImages.isEmpty
                    || !owner.pendingPDFURLs.isEmpty || !owner.attachedContexts.isEmpty || owner.replyQuote != nil
                {
                    include(owner.sessionProfileID ?? owner.profileScopeID, owner.navigationSessionID)
                }
            }
        }
        return result
    }
}

extension SessionComposerDraft {
    var hasUnsentContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty || !pdfURLs.isEmpty
            || !contexts.isEmpty || replyQuote != nil
    }
}
