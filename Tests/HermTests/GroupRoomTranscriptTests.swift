import Foundation
import Testing

@testable import Herm

@MainActor
struct GroupRoomTranscriptTests {
    private func event(_ seq: Int, _ kind: GroupRoomEvent.Kind, _ thread: String?, text: String = "") -> GroupRoomEvent
    {
        GroupRoomEvent(
            id: "e\(seq)", seq: seq, kind: kind, text: text, createdAt: Date(timeIntervalSince1970: Double(seq)),
            threadID: thread)
    }

    @Test func threadsKeepLegacyMessagesNoticesDurationsAndUnreadRepliesInLogOrder() {
        let history = GroupRoomTranscript(
            events: [
                event(1, .user, nil), event(2, .started(memberID: "a"), "side"),
                event(3, .user, "side", text: "Side topic"), event(4, .notice, nil),
                event(5, .started(memberID: "a"), "main"), event(6, .member(memberID: "a"), "side"),
                event(7, .failed(memberID: "a"), nil), event(8, .started(memberID: "b"), "other"),
                event(9, .user, "side", text: "Later title"), event(10, .notice, "other"),
            ],
            signals: [
                .init(
                    seq: 11, kind: .settled(memberID: "b", passed: true), threadID: "side", discussionID: "e3",
                    seenThroughSeq: 6),
                .init(seq: 12, kind: .ended(bounded: true), threadID: "side", discussionID: "e3"),
            ])
        let side = history.selection("side")
        #expect(side === history.selection("side"))
        #expect(side.events.map(\.seq) == [2, 3, 4, 6, 9])
        #expect(side.rows.map(\.seq) == [3, 4, 6, 9])
        #expect(side.durations == ["e6": 4])
        #expect(side.receipts["e6"] == ["b"])
        #expect(side.footers["e9"]?.first?.discussionID == "e3")
        #expect(history.selection("main").rows.map(\.seq) == [1, 4, 7])
        #expect(history.selection("other").openTurnMembers == ["b"])
        #expect(history.openTurnMembers == ["b"])
        #expect(history.lastReplies["a"]?.seq == 6)
        #expect(history.latestReplySeq == ["side": 6])
        #expect(history.lastActivity["side"] == Date(timeIntervalSince1970: 9))
        let threads = history.threads(adding: ["side", "draft", "draft"], hiding: ["other", "main"])
        #expect(threads.map(\.id) == ["main", "side", "draft"])
        #expect(threads.map(\.title) == ["Main", "Side topic", "New thread"])
    }

    @Test func longRoomReusesItsThreadProjectionsAcrossWindowAndDraftUpdates() {
        var events: [GroupRoomEvent] = []
        var signals: [GroupRoomSignal] = []
        for turn in 0..<2_048 {
            let seq = turn * 6
            let thread = "t\(turn % 64)"
            let member = "bot\((turn / 64) % 4)"
            events.append(event(seq, .user, thread, text: "Review \(turn)"))
            events.append(event(seq + 1, .started(memberID: member), thread))
            events.append(
                event(
                    seq + 2, .member(memberID: member), thread,
                    text: "## Review\n\n- **Result** for @\(member) in `Sources/App.swift`"))
            events.append(event(seq + 3, .notice, thread))
            signals.append(
                .init(
                    seq: seq + 4, kind: .settled(memberID: member, passed: false), threadID: thread,
                    discussionID: "e\(seq)"))
            signals.append(.init(seq: seq + 5, kind: .ended(bounded: true), threadID: thread, discussionID: "e\(seq)"))
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let history = GroupRoomTranscript(events: events, signals: signals)
        let first = history.selection("t0")
        let second = history.selection("t63")
        let prepared = DispatchTime.now().uptimeNanoseconds
        #expect(first.rows.count == 96 && second.durations.count == 32)
        #expect(first.footers.count == 32 && history.threadIDs.count == 65)
        for _ in 0..<120 {
            #expect(history.selection("t0") === first && history.selection("t63") === second)
            #expect(history.threads(adding: [], hiding: []).count == 65)
        }
        let finished = DispatchTime.now().uptimeNanoseconds
        if ProcessInfo.processInfo.environment["HERM_SCROLL_PROFILE"] == "1" {
            print(
                "group_room events=\(events.count) signals=\(signals.count) threads=64 cold_two_threads_ms=\(Double(prepared - start) / 1e6) repeat_120_pairs_ms=\(Double(finished - prepared) / 1e6)"
            )
        }
    }

    @Test func liveRepliesReuseOtherThreadsAndOlderPagesPreserveRoomOrder() {
        let original = (0..<1_500).map { turn in
            event(turn + 10, .member(memberID: "member"), turn.isMultiple(of: 2) ? "main" : "side", text: "## Result")
        }
        let history = GroupRoomTranscript(events: original, signals: [])
        let main = history.selection("main")
        let side = history.selection("side")
        let reply = event(1_510, .member(memberID: "member"), "side")
        let appended = history.merging(events: [reply], signals: [], prepending: false)
        #expect(appended.selection("main") === main)
        #expect(appended.selection("side").rows == side.rows + [reply])
        #expect(appended.latestReplySeq["side"] == reply.seq)

        let notice = event(1, .notice, nil)
        let oldPrompt = event(2, .user, "side", text: "Original title")
        let merged = appended.merging(events: [notice, oldPrompt], signals: [], prepending: true)
        #expect(merged.events == [notice, oldPrompt] + original + [reply])
        #expect(merged.selection("main").rows == [notice] + main.rows)
        #expect(merged.selection("side").rows == [notice, oldPrompt] + side.rows + [reply])
        #expect(merged.titles["side"] == "Original title")
        #expect(merged.lastReplies["member"] == reply)
    }
}
