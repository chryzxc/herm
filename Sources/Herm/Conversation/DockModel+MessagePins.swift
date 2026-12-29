import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    func canPinMessage(_ message: ChatMessage) -> Bool {
        sessionActionsReady && messagePinsSupported && !isUpdatingMessagePin && message.id != streamingMessageID
            && storedMessageReferences[message.id] != nil
            && message.systemEvent == nil && message.kanbanNotice == nil && !message.isError
    }

    func isMessagePinned(_ message: ChatMessage) -> Bool {
        guard let reference = storedMessageReferences[message.id] else { return false }
        return reference.uid.map { pinnedMessageUIDs.contains($0) } ?? pinnedMessageRowIDs.contains(reference.rowID)
    }

    func clearMessagePins() {
        pinnedMessages = []
        messagePinsSupported = false
        isLoadingMessagePins = false
        updatingMessagePinRowID = nil
        messagePinError = nil
        messagePinMutationFeedback = nil
        storedMessageReferences = [:]

    }

    /// Pins live in Herm's own store as references; Hermes has no pin feature to ask.
    func refreshMessagePins() async {
        guard let owner = navigationSessionID else { return }
        let generation = sessionResumeGeneration
        let profile = sessionProfileID
        await messagePinStore.prepare()
        guard !Task.isCancelled, !hasShutDown, generation == sessionResumeGeneration,
            owner == navigationSessionID, profile == sessionProfileID
        else { return }
        reloadMessagePins()
    }

    func reloadMessagePins() {
        guard let owner = navigationSessionID else { return }
        let records = messagePinStore.pins(profile: sessionProfileID, sessionID: owner)
        let targets = pinTargets(records)
        var missing = Set(targets.compactMap { $0 })
        var previews: [UUID: String] = [:]
        for message in messages.reversed() {
            if missing.isEmpty { break }
            guard missing.remove(message.id) != nil else { continue }
            previews[message.id] = message.text
        }
        let refreshed = zip(records, targets).map { record, id in
            PinnedMessage(record: record, preview: id.flatMap { previews[$0] }.map(record.excerpt(in:)) ?? "")
        }
        if pinnedMessages != refreshed { pinnedMessages = refreshed }
        if !messagePinsSupported { messagePinsSupported = true }
        if messagePinError != messagePinMutationFeedback?.error { messagePinError = messagePinMutationFeedback?.error }
    }

    /// The row index covers normal reads; one reverse pass handles legacy references and ID remaps.
    private func pinTargets(_ records: [MessagePinRecord]) -> [UUID?] {
        var legacy: (uids: [String: UUID], rows: [Int: UUID])?
        return records.map { record in
            let pin = PinnedMessage(record: record, preview: "")
            if let indexed = transcriptMessageIDsByRowID[record.rowID],
                let reference = storedMessageReferences[indexed], pin.matches(reference)
            {
                return indexed
            }
            if legacy == nil {
                var uids: [String: UUID] = [:]
                var rows: [Int: UUID] = [:]
                for (id, reference) in storedMessageReferences {
                    if let uid = reference.uid {
                        if uids[uid] == nil { uids[uid] = id }
                    } else if rows[reference.rowID] == nil {
                        rows[reference.rowID] = id
                    }
                }
                legacy = (uids, rows)
            }
            return legacy?.uids[pin.uid] ?? legacy?.rows[pin.rowID]
        }
    }

    func toggleMessagePinned(_ message: ChatMessage) async {
        guard canPinMessage(message), let reference = storedMessageReferences[message.id] else { return }
        setMessagePinned(
            MessagePinRecord(
                rowID: reference.rowID, uid: reference.uid, role: message.role == .user ? "user" : "assistant"),
            pinned: !isMessagePinned(message))
    }

    func setMessagePinned(_ record: MessagePinRecord, pinned: Bool) {
        guard sessionActionsReady, messagePinsSupported, let owner = navigationSessionID else { return }
        var records = messagePinStore.pins(profile: sessionProfileID, sessionID: owner)
        if let index = records.firstIndex(where: { $0.rowID == record.rowID }) {
            if pinned { records[index] = record } else { records.remove(at: index) }
        } else if pinned {
            records.append(record)
        }
        guard messagePinStore.save(records, profile: sessionProfileID, sessionID: owner) else {
            recordMessagePinFeedback(error: "Couldn’t save pinned messages.")
            return
        }
        recordMessagePinFeedback(error: nil)
        reloadMessagePins()
    }

    private func recordMessagePinFeedback(error: String?) {
        messagePinError = error
        messagePinMutationFeedback = MessagePinMutationFeedback(error: error)
    }

    func messageID(forPin pin: PinnedMessage) async -> UUID? {
        let generation = sessionResumeGeneration
        if let id = pinTargets([pin.record]).first.flatMap({ $0 }),
            messages.contains(where: { $0.id == id })
        {
            return id
        }
        _ = await loadTranscriptHistory(through: pin.rowID)
        guard generation == sessionResumeGeneration else { return nil }
        reloadMessagePins()
        guard let id = pinTargets([pin.record]).first.flatMap({ $0 }),
            messages.contains(where: { $0.id == id })
        else {
            messagePinError =
                "The pinned message is no longer in the loaded history. Refresh the conversation and try again."
            return nil
        }
        return id
    }

    func applyMessagePinReceipt(_ receipt: [String: Any]?, assistantMessageID: UUID?) {
        guard let receipt, receipt["complete"] as? Bool == true else { return }
        if let id = assistantMessageID,
            let rowID = TranscriptHistoryPaging.rowID(receipt, key: "final_assistant_row_id"), rowID > 0
        {
            storedMessageReferences[id] = StoredMessageReference(rowID: rowID, uid: nil)
            setTranscriptRowID(rowID, message: id)
        }
    }

    /// The message for a stored row, or the next loaded message after it when
    /// that row itself has no visible message.
    func loadedMessageID(forRowID rowID: Int) -> UUID? {
        if let exact = transcriptMessageIDsByRowID[rowID] { return exact }
        guard transcriptHistoryCursor?.seenRowIDs.contains(rowID) == true,
            let next = transcriptMessageIDsByRowID.keys.lazy.filter({ $0 > rowID }).min()
        else { return nil }
        return transcriptMessageIDsByRowID[next]
    }
}
