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

    /// Adds a moved draft after anything already waiting in this new chat.
    /// Bot mentions and project folders only mean something on the gateway they came from.
    fileprivate func addMovedDraft(_ moved: SessionComposerDraft, sameGateway: Bool) {
        let waiting = composerDraftSnapshot()
        let known = Set(waiting?.contexts.map(\.id) ?? [])
        let contexts = moved.contexts.filter { !known.contains($0.id) }.map { context in
            var context = context
            if !sameGateway { context.projectPath = nil }
            return context
        }
        let pdfs = waiting?.pdfURLs ?? []
        // Mention ranges are offsets into the text, so they survive only when nothing precedes it.
        let keepsMentions = sameGateway && waiting?.text.isEmpty != false
        applyComposerDraft(
            SessionComposerDraft(
                text: [waiting?.text ?? "", moved.text].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                images: (waiting?.images ?? []) + moved.images,
                pdfURLs: pdfs + moved.pdfURLs.filter { !pdfs.contains($0) },
                contexts: (waiting?.contexts ?? []) + contexts,
                replyQuote: moved.replyQuote ?? waiting?.replyQuote,
                attachmentError: moved.attachmentError ?? waiting?.attachmentError,
                pdfError: moved.pdfError ?? waiting?.pdfError,
                botMentions: keepsMentions ? moved.botMentions : waiting?.botMentions ?? []))
    }

    func discardComposerDraft(for key: SessionComposerDraft.Key) {
        guard let snapshot = composerDrafts.removeValue(forKey: key) else { return }
        snapshot.discardAttachments()
    }
}

/// Carries an unsent draft into a new chat that may reuse the same editor.
@MainActor
struct ComposerDraftMove {
    private let source: DockModel
    private let key: SessionComposerDraft.Key
    private let design: DesignOwner?
    private let projectPath: String?
    private let projectWasPicked: Bool
    private let worktree: String?

    init(from source: DockModel) {
        self.source = source
        key = source.composerDraftKey
        design = DesignOwner(source)
        projectPath = source.newSessionProjectPath
        projectWasPicked = source.newSessionProjectWasPicked
        worktree = source.pendingWorktreeDirectory
    }

    /// Call right after `target` started its new chat.
    func finish(in target: DockModel) {
        let sameGateway = target.gatewaySettings.id == source.gatewaySettings.id
        let draft: SessionComposerDraft?
        if target !== source {
            draft = source.takeComposerDraft()
        } else if key == target.composerDraftKey {
            draft = nil  // The new chat already restored it.
        } else {
            draft = target.composerDrafts.removeValue(forKey: key)
        }
        if let draft { target.addMovedDraft(draft, sameGateway: sameGateway) }
        guard sameGateway else { return }
        if target === source { target.designDrafts.move(from: design, to: DesignOwner(target)) }
        if let projectPath {
            target.chooseNewChatProject(projectPath)
            target.newSessionProjectWasPicked = projectWasPicked
            target.pendingWorktreeDirectory = worktree
        }
    }
}
