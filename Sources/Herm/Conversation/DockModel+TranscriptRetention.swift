import Foundation

extension DockModel {
    var canReleaseTranscriptHistoryAtTail: Bool {
        messages.count > TranscriptHistoryPaging.conversationRetainedMessageLimit
            && !hasShutDown && !isLoadingEarlierTranscript && !isRestoringSession && sessionTranscriptPreview == nil
            && transcriptSearchHosts.isEmpty && transcriptHistoryReaders.allObjects.isEmpty
            && visibleTranscriptCoordinators.allObjects.allSatisfy {
                $0.presentation.isAtBottom && $0.pendingPage == nil && !$0.controller.isUserScrolling
            }
    }

    /// Over a long visit, completed live turns can outgrow the initial stored
    /// page even if the user never scrolls back. Verify a new boundary before
    /// trimming. A count of display messages cannot replace a Hermes row offset.
    func scheduleLiveTranscriptRetention() {
        guard liveTranscriptRetentionTask == nil, canCompactLiveTranscript,
            liveTranscriptRetentionRetryAfter.map({ $0 <= .now }) ?? true,
            let storageID = sessionStorageID, let oldest = messages.first, hasStoredTranscriptRow(for: oldest.id)
        else { return }
        let profileID = sessionProfileID ?? profileScopeID
        let previousCursor = transcriptHistoryCursor
        let generation = sessionResumeGeneration
        liveTranscriptRetentionTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.liveTranscriptRetentionTask = nil } }
            guard self.canCompactLiveTranscript else { return }
            // Back off when there is no proven cut, rather than rereading on every completed turn.
            self.liveTranscriptRetentionRetryAfter = .now.advanced(by: .seconds(30))
            guard
                let loaded = try? await self.fetchEarlierTranscriptRows(
                    from: TranscriptHistoryCursor(storageSessionID: storageID, profileID: profileID),
                    limit: TranscriptHistoryPaging.conversationBufferRowLimit,
                    minimumDisplayRows: ConversationMessageWindow.initialLimit,
                    maximumPages: TranscriptHistoryPaging.maximumConversationBufferPages, alignToTurn: true),
                loaded.cursor.hasMore
            else { return }
            let (restored, _) = await Self.parseMessagesOffMain(
                loaded.rows, defaultBotProfileID: nil, defaultBotDisplayName: nil, priority: .utility)
            guard !Task.isCancelled, self.canCompactLiveTranscript,
                generation == self.sessionResumeGeneration, storageID == self.sessionStorageID,
                profileID == (self.sessionProfileID ?? self.profileScopeID),
                self.transcriptHistoryCursor == previousCursor,
                let boundary = self.confirmedRetentionBoundary(restored, cursor: loaded.cursor)
            else { return }
            self.discardStoredTranscriptPrefix(before: boundary, cursor: loaded.cursor)
            self.liveTranscriptRetentionRetryAfter = nil
        }
    }

    func cancelLiveTranscriptRetention() {
        liveTranscriptRetentionTask?.cancel()
        liveTranscriptRetentionTask = nil
        liveTranscriptRetentionRetryAfter = nil
    }

    private var canCompactLiveTranscript: Bool {
        canReleaseTranscriptHistoryAtTail && sessionTranscriptLoadState == .ready && status == .idle && !isSending
            && streamingMessageID == nil && compactingSessionID == nil && !isShowingReadOnlyStoredTranscript
    }

    private func confirmedRetentionBoundary(_ restored: RestoredTranscript, cursor: TranscriptHistoryCursor) -> Int? {
        guard restored.messages.first?.role == .user, restored.messages.first?.systemEvent == nil else { return nil }
        var known = [UUID: UUID]()
        for (rowID, restoredID) in restored.rowIDs {
            guard let currentID = transcriptMessageIDsByRowID[rowID],
                known[restoredID].map({ $0 == currentID }) ?? true
            else { return nil }
            known[restoredID] = currentID
        }
        let sequence = restored.messages.compactMap { known[$0.id] }
        let mapped = Set(sequence)
        guard sequence.count == restored.messages.count, sequence.count == mapped.count,
            let first = sequence.first, let boundary = messages.firstIndex(where: { $0.id == first }),
            boundary >= ConversationMessageWindow.initialLimit,
            messages.count - boundary >= SessionTranscriptCache.messageLimit,
            messages[boundary...].lazy.map(\.id).filter({ mapped.contains($0) }).elementsEqual(sequence),
            messages[..<boundary].allSatisfy({ hasStoredTranscriptRow(for: $0.id) }),
            cursor.seenRowIDs.allSatisfy({ row in
                transcriptMessageIDsByRowID[row].map { mapped.contains($0) } ?? true
            })
        else { return nil }
        return boundary
    }

    func discardStoredTranscriptPrefix(before boundary: Int, cursor: TranscriptHistoryCursor) {
        let retained = Array(messages[boundary...])
        let rows = transcriptRowIDs(for: retained)
        let evicted = Set(messages[..<boundary].lazy.map(\.id))
        var cursor = cursor
        cursor.seenRowIDs.formUnion(rows.keys)
        replaceTranscriptRowIDs(rows)
        storedMessageReferences = storedMessageReferences.filter { !evicted.contains($0.key) }
        clearStoredSearch()
        cachedMessageNavigatorItems = nil
        transcriptHistoryCursor = cursor
        transcriptHistoryCheckpoint = nil
        lastTranscriptPrepend = nil
        messages = retained
    }
}
