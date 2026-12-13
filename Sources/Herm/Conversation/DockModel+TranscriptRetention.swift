import Foundation

extension DockModel {
    var canReleaseTranscriptHistoryAtTail: Bool {
        messages.count > TranscriptHistoryPaging.conversationRetainedMessageLimit
            && !hasShutDown && !isLoadingEarlierTranscript && !isRestoringSession && sessionTranscriptPreview == nil
            && transcriptSearchHosts.isEmpty
            && visibleTranscriptCoordinators.allObjects.allSatisfy {
                $0.presentation.isAtBottom && $0.pendingPage == nil && !$0.controller.isUserScrolling
            }
    }

    /// Over a long visit, completed live turns can outgrow the initial stored
    /// page even if the user never scrolls back. Verify a new boundary before
    /// trimming. A count of display messages cannot replace a Hermes row offset.
    func scheduleLiveTranscriptRetention() {
        guard liveTranscriptRetentionTask == nil, canCompactLiveTranscript else { return }
        if transcriptHistoryCheckpoint == nil, let cursor = transcriptHistoryCursor,
            let boundary = messages.firstIndex(where: { $0.systemEvent?.isTransient != true && !isArchivedBotRow($0) }),
            boundary >= ConversationMessageWindow.initialLimit,
            messages.count - boundary >= ConversationMessageWindow.initialLimit
        {
            discardStoredTranscriptPrefix(before: boundary, cursor: cursor)
        }
        guard canCompactLiveTranscript,
            liveTranscriptRetentionRetryAfter.map({ $0 <= .now }) ?? true,
            let storageID = sessionStorageID,
            let oldest = messages.first(where: { $0.systemEvent?.isTransient != true && !isArchivedBotRow($0) }),
            hasStoredTranscriptRow(for: oldest.id)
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
            canDiscardTranscriptPrefix(before: boundary),
            cursor.seenRowIDs.allSatisfy({ row in
                transcriptMessageIDsByRowID[row].map { mapped.contains($0) } ?? true
            })
        else { return nil }
        return boundary
    }

    func canDiscardTranscriptPrefix(before boundary: Int) -> Bool {
        messages[..<boundary].allSatisfy {
            $0.systemEvent?.isTransient == true || hasStoredTranscriptRow(for: $0.id) || isArchivedBotRow($0)
        }
    }

    private func isArchivedBotRow(_ message: ChatMessage) -> Bool {
        guard let row = message.botArchiveRow, row.messageID == message.id, let record = botArchiveRecord(for: row)
        else { return false }
        return !record.isLive && (message.role == .user || record.updatedAt == row.updatedAt)
    }

    func botArchiveRecord(for row: BotTranscriptProjection.ArchiveRow) -> BotActivityRecord? {
        guard let location = botActivityIndex.location(for: row.recordID, origin: row.owner) else { return nil }
        return botActivityBySessionID[location.sessionID]?[location.index]
    }

    func discardStoredTranscriptPrefix(before boundary: Int, cursor: TranscriptHistoryCursor) {
        let retained = Array(messages[boundary...])
        let rows = transcriptRowIDs(for: retained)
        let evicted = Set(messages[..<boundary].lazy.map(\.id))
        let archived = messages[..<boundary].compactMap { message in
            hasStoredTranscriptRow(for: message.id) ? nil : message.botArchiveRow
        }
        if !archived.isEmpty {
            deferredBotArchiveRows.append(contentsOf: archived)
            deferredBotArchiveRows.sort { $0.position < $1.position }
        }
        systemEventMessageIDs = systemEventMessageIDs.filter { !evicted.contains($0.value) }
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

    /// Materialize only the archive rows reached by a stored page. Rows older
    /// than all stored history have their own bounded scrollback pages.
    func restoreBotArchiveRows(beforeStoredRows stored: [ChatMessage], oldestDate: Date?, archivePage: Bool)
        -> [ChatMessage]
    {
        guard !deferredBotArchiveRows.isEmpty else { return stored }
        let start: Int
        if archivePage {
            start = max(0, deferredBotArchiveRows.count - ConversationMessageWindow.pageSize)
        } else if let oldestDate {
            start = deferredBotArchiveRows.firstIndex { $0.position >= oldestDate } ?? deferredBotArchiveRows.count
        } else {
            return stored
        }
        guard start < deferredBotArchiveRows.count else { return stored }
        let ids = currentSessionIDs
        let archived = deferredBotArchiveRows[start...].compactMap { reference -> ChatMessage? in
            guard let record = botArchiveRecord(for: reference) else { return nil }
            return BotTranscriptProjection.restore(reference, record: record, sessionIDs: ids)
        }
        deferredBotArchiveRows.removeSubrange(start...)
        guard !stored.isEmpty, !archived.isEmpty else { return stored.isEmpty ? archived : stored }
        let storedIDs = Set(stored.lazy.map(\.id))
        let available = archived.filter { !storedIDs.contains($0.id) }
        var next = available.startIndex
        var result: [ChatMessage] = []
        result.reserveCapacity(stored.count + available.count)
        for message in stored {
            while next < available.endIndex,
                (available[next].botArchiveRow?.position ?? available[next].timestamp) < message.timestamp
            {
                result.append(available[next])
                next += 1
            }
            result.append(message)
        }
        result.append(contentsOf: available[next...])
        return result
    }
}
