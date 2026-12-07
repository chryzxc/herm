import Foundation

extension DockModel {
    /// Only Hermes' auto-title event proves an existing title was generated, not a list or title read.
    func observeAutomaticTitle(_ event: HermesEventRouter.Event) {
        guard let sessionID, event.envelopeSessionID == sessionID, storedTranscriptAttach == nil,
            let storedID = event.payload["session_id"] as? String, storedID == (sessionStorageID ?? sessionID),
            [event.params["profile"] as? String, event.payload["profile"] as? String].compactMap({ $0 })
                .allSatisfy({ Self.normalizedProfileID($0) == (sessionProfileID ?? profileScopeID) }),
            let title = event.payload["title"] as? String, !title.isEmpty
        else { return }
        observedAutomaticTitle = (sessionResumeGeneration, title)
    }

    func nameSessionAfterReply(_ owner: String, reply: String) {
        guard automaticSessionNamingEnabled, storedTranscriptAttach == nil, !reply.isEmpty,
            let sessionID, owner == sessionID, !autoTitleAttempts.contains(sessionID),
            let prompt = messages.first(where: { $0.role == .user })?.text, !prompt.isEmpty
        else { return }
        guard OnDeviceAssist.isAvailable else { return }
        autoTitleAttempts.insert(sessionID)
        let context = SessionTitleContext(prompt: prompt, reply: reply)
        let generation = sessionResumeGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.automaticSessionNamingEnabled,
                self.ownsAutomaticTitle(sessionID, generation: generation)
            else { return }
            let knownTitle =
                self.currentSessionTitle
                ?? self.sessions.first(where: { $0.id == self.navigationSessionID })?.title ?? ""
            guard
                knownTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || (self.observedAutomaticTitle?.generation == generation && context.isCommandTitle(knownTitle)),
                let title = await OnDeviceAssist.titleSession(context)
            else { return }
            await self.persistAutomaticTitle(
                title, context: context, sessionID: sessionID, generation: generation,
                namingEnabled: { self.automaticSessionNamingEnabled })
        }
    }

    func persistAutomaticTitle(
        _ title: String, context: SessionTitleContext, sessionID: String, generation: Int, namingEnabled: () -> Bool
    ) async {
        let rpc = HermesControlRPC(client: controlRPCClient)
        // Re-read after generation so a newer backend title or manual rename takes precedence.
        guard namingEnabled(), ownsAutomaticTitle(sessionID, generation: generation),
            let result = try? await rpc.sessionTitle(sessionID: sessionID),
            let storedTitle = result["title"] as? String,
            namingEnabled(), ownsAutomaticTitle(sessionID, generation: generation),
            context.mayReplace(
                storedTitle,
                observedAutomaticTitle: observedAutomaticTitle?.generation == generation
                    ? observedAutomaticTitle?.title : nil),
            let saved = try? await rpc.setSessionTitle(sessionID: sessionID, title: title),
            saved["pending"] as? Bool != true, saved["title"] as? String == title,
            ownsAutomaticTitle(sessionID, generation: generation)
        else { return }
        updateCurrentSessionTitle(title)
        loadSessions(quiet: true)
    }

    private func ownsAutomaticTitle(_ sessionID: String, generation: Int) -> Bool {
        !hasShutDown && self.sessionID == sessionID
            && sessionResumeGeneration == generation && storedTranscriptAttach == nil
            && (renamingSessionID == nil || renamingSessionID != navigationSessionID)
    }

    private var automaticSessionNamingEnabled: Bool {
        UserDefaults.standard.object(forKey: OnDeviceAssist.nameSessionsKey) as? Bool ?? true
    }
}
