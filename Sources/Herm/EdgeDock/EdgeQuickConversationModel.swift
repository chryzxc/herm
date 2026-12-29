import Combine
import Foundation

/// A disposable chat projection; Hermes owns its history and the notch owns its draft.
@MainActor
final class EdgeQuickConversationModel: ObservableObject {
    @Published private(set) var conversation: DockModel?
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    private(set) var gatewayUnavailable = false
    private var destinationKey: String?
    private var generation = UUID()
    private var projection: DisposableChatProjection?
    private var statusLink: AnyCancellable?
    private var identityLink: AnyCancellable?
    private let preservesTabDrafts: Bool
    private var parkedDrafts: [String: SessionComposerDraft] = [:]
    private var readyConnectionEpoch: Int?
    private var warmDeadline: ContinuousClock.Instant?
    private var warmExpiryTask: Task<Void, Never>?

    init(preservesTabDrafts: Bool = false) {
        self.preservesTabDrafts = preservesTabDrafts
    }

    var onSessionIdentityChange: ((DockModel) -> Void)?

    var unavailableReason: String? {
        if isLoading { return "Wait for the conversation to finish loading." }
        if loadFailed { return "Reload the conversation before sending another message." }
        return conversation?.quickMessageUnavailableReason(for: conversation?.workflowSession)
    }

    var paneLoadFailed: Bool { loadFailed || conversation?.sessionTranscriptLoadState.failureMessage != nil }

    /// Owns the hands-free call separately from the workspace's selected chat.
    func prepareVoice(runtime: DockModel) -> DockModel {
        let model = prepare(QuickDestination(), runtime: runtime, voiceTimers: runtime.voiceTimers)
        model.isNotchVoiceConversation = true
        model.voiceAssistant.preferenceDefaults = runtime.defaults
        model.botMode = runtime.botMode
        model.briefingFacts = { [weak runtime] in await runtime?.briefingFacts?() ?? VoiceBriefing.Facts() }
        return model
    }

    private func prepare(
        _ destination: QuickDestination, runtime: DockModel, voiceTimers: VoiceTimerBoard? = nil
    ) -> DockModel {
        if projection?.isOwned(by: runtime) == true, destinationKey == destination.sessionKey, let conversation {
            return conversation
        }
        park()
        destinationKey = destination.sessionKey
        let projection = DisposableChatProjection(
            surface: .quick, profileID: destination.profileID, sessionID: destination.sessionID,
            runtime: runtime, voiceTimers: voiceTimers)
        self.projection = projection
        let model = projection.model
        model.defaultBotName = runtime.defaultBotName
        conversation = model

        statusLink = Publishers.CombineLatest4(
            model.$status.removeDuplicates(), model.$isSending.removeDuplicates(),
            model.$isRestoringSession.removeDuplicates(), model.$sessionTranscriptLoadState.removeDuplicates()
        )
        .sink { [weak self, weak runtime] _, _, _, loadState in
            guard let self else { return }
            if loadState == .ready, loadFailed, !isLoading, let runtime, runtime.isHermesConnected {
                readyConnectionEpoch = runtime.botSelectionConnectionEpoch
                loadFailed = false
            }
            objectWillChange.send()
        }
        if onSessionIdentityChange != nil {
            identityLink = model.$sessionStorageID.combineLatest(model.$sessionID)
                .map { $0 ?? $1 }.removeDuplicates().receive(on: DispatchQueue.main)
                .sink { [weak self, weak model] _ in
                    guard let self, let model, conversation === model, !isLoading else { return }
                    onSessionIdentityChange?(model)
                }
        }
        return model
    }

    func load(_ destination: QuickDestination, runtime: DockModel) async {
        guard !Task.isCancelled, let task = startLoad(destination, runtime: runtime) else { return }
        await withTaskCancellationHandler {
            _ = await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// An unsent chat; Hermes creates its session with the first message.
    func startNewChat(_ destination: QuickDestination, runtime: DockModel) {
        prepare(destination, runtime: runtime).newChat(profileID: destination.profileID)
    }

    /// `botChat` opens a bot's main chat, which Hermes may create or resolve from its placeholder.
    @discardableResult
    func startLoad(
        _ destination: QuickDestination, runtime: DockModel, botChat: HermesSession? = nil,
        passive: Bool = false
    ) -> Task<Bool, Never>? {
        guard runtime.secondaryGatewaySettings?.id == destination.gatewayID,
            let session = botChat ?? destination.session
        else {
            park()
            return nil
        }
        cancelWarmExpiry()
        warmDeadline = nil
        let model = prepare(destination, runtime: runtime)
        let request = UUID()
        generation = request
        isLoading = true
        loadFailed = false
        model.isRestoringSession = true
        let epoch = runtime.botSelectionConnectionEpoch
        // Reloading a failed chat must not drop what is waiting in its composer.
        let waiting = botChat == nil ? nil : model.takeComposerDraft()
        if passive {
            model.holdQueuedPromptsForExternalNavigation(sessionID: session.id, profileID: destination.profileID)
        }
        let resume = model.startSessionResume(
            session, reportFailure: true, profileID: botChat == nil ? nil : destination.profileID,
            reviewUnread: !passive, isBotChatOpen: botChat != nil)
        if let waiting { model.applyComposerDraft(waiting) }
        if let parked = parkedDrafts.removeValue(forKey: destination.sessionKey) {
            model.applyComposerDraft(parked)
        }
        return Task { [weak self, weak model] in
            let loaded = await withTaskCancellationHandler {
                await resume.value
            } onCancel: {
                resume.cancel()
            }
            guard let self, let model, generation == request else { return false }
            model.isRestoringSession = false
            loadFailed = !loaded
            readyConnectionEpoch = loaded ? epoch : nil
            isLoading = false
            if loaded { onSessionIdentityChange?(model) }
            return loaded
        }
    }

    func retarget(_ destination: QuickDestination) { destinationKey = destination.sessionKey }

    func canReuse(
        _ destination: QuickDestination, runtime: DockModel, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let conversation, projection?.isOwned(by: runtime) == true,
            destinationKey == destination.sessionKey, conversation.navigationSessionID == destination.sessionID,
            readyConnectionEpoch == runtime.botSelectionConnectionEpoch, warmDeadline.map({ now < $0 }) != false
        else { return false }
        return runtime.isHermesConnected && !isLoading && !paneLoadFailed && conversation.sessionActionsReady
    }

    func parkWarm() {
        conversation?.markPopoverHidden()
        // A bounded grace period avoids retaining long transcripts or serving old
        // data indefinitely when another client writes without gateway events.
        let deadline = warmDeadline ?? (.now + .seconds(30))
        warmDeadline = deadline
        cancelWarmExpiry()
        warmExpiryTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.park()
        }
    }

    func reuseWarm(_ destination: QuickDestination, runtime: DockModel) -> Bool {
        guard canReuse(destination, runtime: runtime) else { return false }
        cancelWarmExpiry()
        return true
    }

    private func cancelWarmExpiry() {
        warmExpiryTask?.cancel()
        warmExpiryTask = nil
    }

    var canParkWarm: Bool {
        guard let conversation else { return false }
        return !isLoading && !paneLoadFailed && conversation.sessionActionsReady
            && conversation.status == .idle && !conversation.isSending && !conversation.hasQueuedOrRedirectingPrompt
            && !conversation.hasLiveDelegationWorkers
            && !conversation.voiceState.isNativeConversationActive && conversation.voiceSessionID == nil
    }

    func markGatewayUnavailable() {
        park()
        gatewayUnavailable = true
        loadFailed = true
    }

    /// Hidden tabs keep their draft, not their full transcript or a second editor.
    func park() {
        if preservesTabDrafts, let destinationKey, let snapshot = conversation?.takeComposerDraft() {
            parkedDrafts[destinationKey] = snapshot
        }
        unload()
    }

    func discardTabDraft(_ destination: QuickDestination) {
        guard preservesTabDrafts else { return }
        let key = destination.sessionKey
        parkedDrafts.removeValue(forKey: key)?.discardAttachments()
        if key == destinationKey { conversation?.takeComposerDraft()?.discardAttachments() }
    }

    func shutdown() {
        if preservesTabDrafts { conversation?.takeComposerDraft()?.discardAttachments() }
        for snapshot in parkedDrafts.values { snapshot.discardAttachments() }
        parkedDrafts.removeAll()
        unload()
    }

    private func unload() {
        cancelWarmExpiry()
        warmDeadline = nil
        gatewayUnavailable = false
        generation = UUID()
        readyConnectionEpoch = nil
        statusLink = nil
        identityLink = nil
        projection?.shutdown(invalidateResume: true)
        projection = nil
        conversation = nil
        destinationKey = nil
        isLoading = false
        loadFailed = false
    }
}
