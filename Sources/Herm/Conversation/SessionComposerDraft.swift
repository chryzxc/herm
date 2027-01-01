import Foundation

/// Unsent input belongs to its conversation, independently of the mounted editor.
struct SessionComposerDraft {
    struct Key: Hashable, Sendable {
        let profileID: String?
        let sessionID: String?
        var projectPath: String? = nil
    }

    let text: String
    let images: [ImageAttachment]
    let pdfURLs: [URL]
    let contexts: [ChatContext]
    let replyQuote: ReplyQuote?
    let attachmentError: String?
    let pdfError: String?
    var botMentions: [ComposerBotMention] = []
    var selection: NSRange?

    func discardAttachments() {
        for image in images { DockModel.removeOwnedImageFile(image) }
    }

    var isEmpty: Bool {
        text.isEmpty && images.isEmpty && pdfURLs.isEmpty && contexts.isEmpty
            && replyQuote == nil && attachmentError == nil && pdfError == nil
    }
}

extension DockModel {
    var composerDraftKey: SessionComposerDraft.Key {
        SessionComposerDraft.Key(
            profileID: Self.normalizedProfileID(sessionProfileID),
            sessionID: navigationSessionID,
            projectPath: navigationSessionID == nil ? newSessionProjectPath : nil
        )
    }

    private func composerDraftSnapshot() -> SessionComposerDraft? {
        var snapshot = SessionComposerDraft(
            text: draft, images: pendingImages, pdfURLs: pendingPDFURLs,
            contexts: attachedContexts, replyQuote: replyQuote,
            attachmentError: pendingAttachmentError, pdfError: pendingPDFError, botMentions: composer.botMentions
        )
        if let view = composer.inputView, !view.hasMarkedText(), view.string == draft {
            snapshot.selection = composer.pendingSelection ?? view.selectedRange()
        }
        return snapshot.isEmpty ? nil : snapshot
    }

    func saveComposerDraft() {
        composerDrafts[composerDraftKey] = composerDraftSnapshot()
    }

    /// Moves file ownership out of a disposable editor before that editor shuts down.
    func takeComposerDraft() -> SessionComposerDraft? {
        guard let snapshot = composerDraftSnapshot() else { return nil }
        applyComposerDraft(nil)
        return snapshot
    }

    func restoreComposerDraft(for key: SessionComposerDraft.Key) {
        // Transfer ownership out of the cache so sending/removing an attachment
        // cannot leave an older draft referring to its deleted temporary file.
        applyComposerDraft(composerDrafts.removeValue(forKey: key))
    }

    func applyComposerDraft(_ snapshot: SessionComposerDraft?) {
        composer.reset(to: snapshot?.text ?? "")
        composer.botMentions = snapshot?.botMentions ?? []
        composer.pendingSelection = snapshot?.selection
        // Unchanged published values would invalidate the entire workspace.
        let images = snapshot?.images ?? []
        if !pendingImages.elementsEqual(images, by: { $0.id == $1.id }) { pendingImages = images }
        let pdfs = snapshot?.pdfURLs ?? []
        if pendingPDFURLs != pdfs { pendingPDFURLs = pdfs }
        let contexts = snapshot?.contexts ?? []
        if attachedContexts != contexts { attachedContexts = contexts }
        if replyQuote != snapshot?.replyQuote { replyQuote = snapshot?.replyQuote }
        if pendingAttachmentError != snapshot?.attachmentError {
            pendingAttachmentError = snapshot?.attachmentError
        }
        if pendingPDFError != snapshot?.pdfError { pendingPDFError = snapshot?.pdfError }
    }

    /// Starts a new chat in `projectPath` and moves the current draft,
    /// attachments included, into it instead of leaving it behind.
    func newChatMovingDraft(projectPath: String) {
        let previous = composerDraftKey
        let design = DesignOwner(self)
        newChat(projectPath: projectPath)
        designDrafts.move(from: design, to: DesignOwner(self))
        pendingWorktreeDirectory = projectPath
        composerDrafts[composerDraftKey] = composerDrafts.removeValue(forKey: previous)
        restoreComposerDraft(for: composerDraftKey)
    }

    func discardComposerDraft(for key: SessionComposerDraft.Key) {
        guard let snapshot = composerDrafts.removeValue(forKey: key) else { return }
        snapshot.discardAttachments()
    }
}
