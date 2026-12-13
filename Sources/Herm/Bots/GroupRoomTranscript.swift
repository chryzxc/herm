import Foundation
import os

/// Immutable room index shared by its readers. Only the small selection cache is mutable.
final class GroupRoomTranscript: Sendable {
    static let empty = GroupRoomTranscript(events: [], signals: [])
    let events: [GroupRoomEvent]
    let signals: [GroupRoomSignal]
    private let index: Index
    private let summaries: [String: [GroupRoundSummary]]
    private let selections = OSAllocatedUnfairLock(initialState: [(thread: String, value: Selection)]())

    var threadIDs: [String] { index.threadIDs }
    var titles: [String: String] { index.titles }
    var lastActivity: [String: Date] { index.lastActivity }
    var lastReplies: [String: GroupRoomEvent] { index.lastReplies }
    var latestReplySeq: [String: Int] { index.latestReplySeq }
    var openTurnMembers: Set<String> { index.openTurnMembers }

    private struct Index: Sendable {
        var threadIDs = [GroupChatStore.mainThreadID]
        var events: [String: [GroupRoomEvent]] = [GroupChatStore.mainThreadID: []]
        var signals: [String: [GroupRoomSignal]] = [:]
        var notices: [GroupRoomEvent] = []
        var titles: [String: String] = [:]
        var lastActivity: [String: Date] = [:]
        var lastReplies: [String: GroupRoomEvent] = [:]
        var latestReplySeq: [String: Int] = [:]
        var openTurnMembers: Set<String> = []

        mutating func append(_ event: GroupRoomEvent) {
            let thread = event.threadID ?? GroupChatStore.mainThreadID
            if events[thread] == nil { threadIDs.append(thread) }
            events[thread, default: []].append(event)
            if event.threadID == nil, event.kind == .notice { notices.append(event) }
            lastActivity[thread] = event.createdAt
            switch event.kind {
            case .user where thread != GroupChatStore.mainThreadID && titles[thread] == nil:
                titles[thread] = String(event.text.prefix(120))
            case .member(let member):
                lastReplies[member] = event
                latestReplySeq[thread] = event.seq
                openTurnMembers.remove(member)
            case .started(let member): openTurnMembers.insert(member)
            case .failed(let member?): openTurnMembers.remove(member)
            default: break
            }
        }
    }

    init(events: [GroupRoomEvent], signals: [GroupRoomSignal]) {
        self.events = events
        self.signals = signals
        var index = Index()
        for event in events { index.append(event) }
        for signal in signals {
            index.signals[signal.threadID ?? GroupChatStore.mainThreadID, default: []].append(signal)
        }
        self.index = index
        summaries = Self.summaries(events: events, signals: signals)
    }

    func merging(events: [GroupRoomEvent], signals: [GroupRoomSignal], prepending: Bool) -> GroupRoomTranscript {
        let next =
            prepending
            ? GroupRoomTranscript(events: events + self.events, signals: signals + self.signals)
            : GroupRoomTranscript(appending: events, signals: signals, to: self)
        let changedThreads = Set(events.map { $0.threadID ?? GroupChatStore.mainThreadID })
            .union(signals.map { $0.threadID ?? GroupChatStore.mainThreadID })
        let changedNotices = events.contains { $0.threadID == nil && $0.kind == .notice }
        let warmed = selections.withLock { $0 }
        for (thread, selection) in warmed {
            if !changedNotices, !changedThreads.contains(thread), summaries[thread] == next.summaries[thread] {
                next.cache(selection, for: thread)
            } else {
                _ = next.selection(thread)
            }
        }
        if warmed.isEmpty { _ = next.selection(GroupChatStore.mainThreadID) }
        return next
    }

    private init(appending events: [GroupRoomEvent], signals: [GroupRoomSignal], to previous: GroupRoomTranscript) {
        self.events = previous.events + events
        self.signals = previous.signals + signals
        var index = previous.index
        for event in events { index.append(event) }
        for signal in signals {
            index.signals[signal.threadID ?? GroupChatStore.mainThreadID, default: []].append(signal)
        }
        self.index = index
        if signals.isEmpty, !events.contains(where: { $0.kind == .user }) {
            summaries = previous.summaries
        } else {
            summaries = Self.summaries(events: self.events, signals: self.signals)
        }
    }

    private static func summaries(events: [GroupRoomEvent], signals: [GroupRoomSignal]) -> [String: [GroupRoundSummary]]
    {
        Dictionary(
            grouping: GroupRoundSummary.summaries(events: events, signals: signals).filter(\.isNotable), by: \.threadID)
    }

    func threads(adding new: [String], hiding closed: Set<String>) -> [(id: String, title: String)] {
        var ids = threadIDs
        if !new.isEmpty {
            var known = Set(ids)
            ids.append(contentsOf: new.filter { known.insert($0).inserted })
        }
        return ids.compactMap { id in
            if id == GroupChatStore.mainThreadID { return (id, "Main") }
            return closed.contains(id) ? nil : (id, titles[id] ?? "New thread")
        }
    }

    func selection(_ thread: String) -> Selection {
        if let cached = selections.withLock({ cache -> Selection? in
            guard let offset = cache.firstIndex(where: { $0.thread == thread }) else { return nil }
            let hit = cache.remove(at: offset)
            cache.append(hit)
            return hit.value
        }) {
            return cached
        }
        var selected = index.events[thread] ?? []
        if thread != GroupChatStore.mainThreadID, !index.notices.isEmpty {
            selected = (selected + index.notices).sorted { $0.seq < $1.seq }
        }
        let value = Selection(
            events: selected, signals: index.signals[thread] ?? [], thread: thread, summaries: summaries[thread] ?? [])
        cache(value, for: thread)
        return value
    }

    private func cache(_ value: Selection, for thread: String) {
        selections.withLock { cache in
            cache.removeAll { $0.thread == thread }
            if cache.count == 4 { cache.removeFirst() }
            cache.append((thread, value))
        }
    }

    final class Selection: Sendable {
        let events: [GroupRoomEvent]
        let rows: [GroupRoomEvent]
        let durations: [String: TimeInterval]
        let footers: [String: [GroupRoundSummary]]
        let receipts: [String: [String]]
        let openTurnMembers: [String]

        fileprivate init(
            events: [GroupRoomEvent], signals: [GroupRoomSignal], thread: String, summaries: [GroupRoundSummary]
        ) {
            self.events = events
            var rows: [GroupRoomEvent] = []
            var starts: [String: GroupRoomEvent] = [:]
            var durations: [String: TimeInterval] = [:]
            for event in events {
                if case .started(let member) = event.kind {
                    starts[member] = event
                } else {
                    rows.append(event)
                    if case .member(let member) = event.kind, let start = starts[member], start.seq < event.seq {
                        durations[event.id] = event.createdAt.timeIntervalSince(start.createdAt)
                    }
                }
            }
            self.rows = rows
            self.durations = durations
            footers = GroupRoundSummary.anchors(summaries, events: rows)
            receipts = GroupReadReceipts.anchors(events: events, signals: signals, thread: thread)
            openTurnMembers = GroupReplying.memberIDs(activity: nil, events: events, thread: thread, isWorking: true)
        }
    }
}
