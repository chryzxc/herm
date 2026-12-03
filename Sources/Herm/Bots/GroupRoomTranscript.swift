import Foundation

/// Shared by the readers of one loaded room. The store discards it when either log changes.
@MainActor
final class GroupRoomTranscript {
    static let empty = GroupRoomTranscript(events: [], signals: [])
    private let events: [GroupRoomEvent]
    private let signals: [GroupRoomSignal]
    private(set) var threadIDs = [GroupChatStore.mainThreadID]
    private(set) var titles: [String: String] = [:]
    private(set) var lastActivity: [String: Date] = [:]
    private(set) var lastReplies: [String: GroupRoomEvent] = [:]
    private(set) var latestReplySeq: [String: Int] = [:]
    private(set) var openTurnMembers: Set<String> = []
    private lazy var summaries = Dictionary(
        grouping: GroupRoundSummary.summaries(events: events, signals: signals).filter(\.isNotable), by: \.threadID)
    private let selections = NSCache<NSString, Selection>()

    init(events: [GroupRoomEvent], signals: [GroupRoomSignal]) {
        self.events = events
        self.signals = signals
        var known = Set(threadIDs)
        for event in events {
            let thread = event.threadID ?? GroupChatStore.mainThreadID
            if known.insert(thread).inserted { threadIDs.append(thread) }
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
        // Multiple windows can read different threads. Don't retain every thread ever opened.
        selections.countLimit = 4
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
        if let cached = selections.object(forKey: thread as NSString) { return cached }
        let selected = events.filter {
            ($0.threadID ?? GroupChatStore.mainThreadID) == thread || ($0.threadID == nil && $0.kind == .notice)
        }
        let value = Selection(events: selected, signals: signals, thread: thread, summaries: summaries[thread] ?? [])
        selections.setObject(value, forKey: thread as NSString)
        return value
    }

    final class Selection {
        let events: [GroupRoomEvent]
        let rows: [GroupRoomEvent]
        let durations: [String: TimeInterval]
        let footers: [String: [GroupRoundSummary]]
        let receipts: [String: [String]]
        let openTurnMembers: [String]

        @MainActor fileprivate init(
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
