import Foundation

extension DockModel {
    func ownsLocalPrompt(session: String, profile: String?) -> Bool {
        session == queuedPromptSessionID
            && (Self.normalizedProfileID(profile) ?? "default")
                == (Self.normalizedProfileID(sessionProfileID ?? profileScopeID) ?? "default")
    }

    func setLocalPause(_ paused: Bool) {
        var items = queuedPrompts
        for index in items.indices
        where ownsLocalPrompt(session: items[index].sessionID, profile: items[index].profileID) {
            items[index].isLocallyPaused = paused
        }
        queuedPrompts = items
        if !paused { drainQueuedPromptIfIdle() }
    }
}
