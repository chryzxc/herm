import AppKit
import Combine
import CryptoKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
@Suite(.serialized)
struct GroupChatTests {
    @Test(arguments: [false, true])
    func editsSupportedRoomMembershipInPlace(supported: Bool) async throws {
        let client = RoomClient()
        client.supportsMemberEditing = supported
        let original = [
            ["member_id": "seat-one", "profile": "writer", "handle": "lead", "display_name": "Writer"],
            ["member_id": "seat-two", "profile": "planner", "handle": "plan"],
        ]
        client.listedRoom = [
            "room_id": "r", "name": "Team", "revision": 4, "latest_seq": 2, "members": original,
        ]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let room = try #require(store.rooms.first)
        let bot = BotSummary(
            id: "reviewer", name: "Reviewer", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)

        let edited = await store.updateMembers(of: room, selected: ["writer", "planner", "reviewer"], bots: [bot])
        #expect(client.groupCreateCount == 0)
        if supported {
            let params = try #require(client.memberEdit)
            #expect(params["room_id"] as? String == room.id)
            #expect(params["expected_revision"] as? Int == 4)
            #expect((params["event_id"] as? String).flatMap(UUID.init(uuidString:)) != nil)
            let members = try #require(params["members"] as? [[String: String]])
            #expect(Array(members.prefix(2)) == original)
            #expect(members.last?["profile"] == "reviewer")
            #expect(edited?.revision == 5)
            #expect(store.rooms.map(\.id) == [room.id])
            #expect(store.rooms.first?.members.map(\.profile) == ["writer", "planner", "reviewer"])
        } else {
            #expect(edited == nil)
            #expect(client.memberEdit == nil)
            #expect(store.rooms == [room])
        }
    }

    @Test func acceptedAttachmentSendClearsDraftWhileRoomRefreshIsPending() async throws {
        let client = RoomClient()
        client.receiptVariant = "exact"
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.statePause = pause
        defer { release.finish() }
        let file = GroupRoomAttachment(id: "a", kind: "file", name: "file.txt", mime: "text/plain", size: 5)
        store.setDraftText("First message", in: "r")
        store.composerDrafts["r"]?.attachments = [file]
        let send = try #require(store.submitDraft(in: "r", thread: GroupChatStore.mainThreadID))
        for _ in 0..<200 where client.sent == nil { try await Task.sleep(for: .milliseconds(5)) }

        #expect(client.sent != nil)
        #expect(store.pendingRooms.contains("r"))
        #expect(store.composerDrafts["r"]?.text == "")
        #expect(store.composerDrafts["r"]?.attachments.isEmpty == true)
        release.finish()
        await send.value
        #expect(!store.pendingRooms.contains("r"))
    }

    @Test func removingOneOfTwoPendingAttachmentsCancelsQueuedSend() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        store.setDraftText("Keep draft", in: "r")
        let file = GroupRoomAttachment(id: "b", kind: "file", name: "second.txt", mime: "text/plain", size: 5)
        store.composerDrafts["r"]?.uploadingCount = 2
        store.composerDrafts["r"]?.uploadID = UUID()
        store.composerDrafts["r"]?.upload = Task {
            // The first upload was removed from the tray while the second was in flight.
            store.composerDrafts["r"]?.attachments = [file]
            store.composerDrafts["r"]?.uploadingCount = 0
            store.composerDrafts["r"]?.upload = nil
            return true
        }
        let send = try #require(store.submitDraft(in: "r", thread: GroupChatStore.mainThreadID))
        await send.value
        #expect(client.sendCount == 0)
        #expect(store.composerDrafts["r"]?.text == "Keep draft")
        #expect(store.composerDrafts["r"]?.attachments == [file])
        #expect(store.composerDrafts["r"]?.submitting == false)
    }

    @Test func unconfirmedAttachmentSendKeepsTheDraft() async throws {
        let client = RoomClient()
        client.receiptVariant = "thread"
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let file = GroupRoomAttachment(id: "a", kind: "file", name: "file.txt", mime: "text/plain", size: 5)
        store.setDraftText("First message", in: "r")
        store.composerDrafts["r"]?.attachments = [file]
        let send = try #require(store.submitDraft(in: "r", thread: GroupChatStore.mainThreadID))
        await send.value

        #expect(store.composerDrafts["r"]?.text == "First message")
        #expect(store.composerDrafts["r"]?.attachments == [file])
        #expect(store.composerDrafts["r"]?.submitting == false)
    }

    @Test(arguments: ["groups.stop", "groups.rename", "groups.approve"])
    func failedRoomActionsKeepTheirErrorAndReleasePendingState(method: String) async throws {
        let client = RoomClient()
        client.failingMethod = method
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        switch method {
        case "groups.stop": await store.stop("r")
        case "groups.rename": await store.rename("r", to: "New name")
        default:
            let approval = try #require(
                GroupRoomApproval([
                    "kind": "approval", "member_id": "m", "task_id": "t", "request_id": "q",
                    "execution_generation": 1,
                ]))
            await store.respond(to: approval, in: "r", approve: true)
        }
        #expect(store.errorMessage?.contains("refused") == true)
        #expect(store.pendingRooms.isEmpty)
    }

    @Test func replyingMembersComeFromLiveDriverActivityInTheSelectedThread() throws {
        let activity = try #require(
            GroupMemberActivity.list(from: [
                "member_activity": [
                    ["member_id": "a", "status": "running", "thread_id": "main", "started_at": 1_700_000_000.0],
                    ["member_id": "b", "status": "queued", "thread_id": "main"],
                    ["member_id": "c", "status": "stopping"],
                    ["member_id": "d", "status": "running", "thread_id": "t-1"],
                    ["status": "running"],
                ]
            ]))
        #expect(activity.count == 4)
        // A stale turn.started row doesn't override the gateway's live view.
        let stale = [GroupRoomEvent(id: "1", seq: 1, kind: .started(memberID: "z"), text: "")]
        #expect(
            GroupReplying.memberIDs(activity: activity, events: stale, thread: "main", isWorking: true) == ["a", "c"])
        #expect(GroupReplying.memberIDs(activity: activity, events: [], thread: "t-1", isWorking: false) == ["d"])
        #expect(GroupReplying.memberIDs(activity: [], events: stale, thread: "main", isWorking: true).isEmpty)
    }

    @Test func pollingStaysFastBetweenChainedMemberTurns() {
        let now = Date(timeIntervalSince1970: 1_000)
        let idle = { (ago: TimeInterval?) in
            GroupChatStore.pollDelay(working: false, lastBusyAt: ago.map { now.addingTimeInterval(-$0) }, now: now)
        }
        #expect(GroupChatStore.pollDelay(working: true, lastBusyAt: nil, now: now) == .seconds(1))
        // The next member's task appears a beat after the previous reply settles.
        #expect(idle(2) == .seconds(1))
        #expect(idle(60) == .seconds(5))
        #expect(idle(nil) == .seconds(5))
    }

    @Test func olderGatewaysFallBackToOpenTurnStartedRows() {
        #expect(GroupMemberActivity.list(from: ["working": true]) == nil)
        let events = [
            GroupRoomEvent(id: "1", seq: 1, kind: .started(memberID: "a"), text: ""),
            GroupRoomEvent(id: "2", seq: 2, kind: .started(memberID: "b"), text: ""),
            GroupRoomEvent(id: "3", seq: 3, kind: .member(memberID: "a"), text: "hi"),
        ]
        #expect(GroupReplying.memberIDs(activity: nil, events: events, thread: "main", isWorking: true) == ["b"])
        #expect(GroupReplying.memberIDs(activity: nil, events: events, thread: "main", isWorking: false).isEmpty)
    }

    @Test func replyingLabelCollapsesLongStacks() {
        #expect(GroupReplying.label([]) == "")
        #expect(GroupReplying.label(["Ada"]) == "Ada is replying")
        #expect(GroupReplying.label(["Ada", "Bo", "Cy"]).hasSuffix("are replying"))
        #expect(GroupReplying.label(["Ada", "Bo", "Cy", "Di", "Ed"]) == "Ada, Bo and 3 others are replying")
    }

    @Test func mapsRoomLogEventsAndSkipsBookkeeping() {
        let rows: [[String: Any]] = [
            ["seq": 1, "event_id": "a", "kind": "room.created", "payload": [:]],
            [
                "seq": 2, "event_id": "b", "kind": "message.user",
                "payload": ["text": "@zephyr hey", "thread_id": "main"],
            ],
            ["seq": 3, "event_id": "c", "kind": "turn.started", "payload": ["member_id": "zephyr"]],
            ["seq": 4, "event_id": "d", "kind": "message.member", "payload": ["member_id": "zephyr", "text": "hi"]],
            ["seq": 5, "event_id": "e", "kind": "turn.failed", "payload": ["member_id": "rook", "error": "boom"]],
            ["seq": 6, "event_id": "f", "kind": "turn.settled", "payload": ["member_id": "zephyr"]],
        ]
        let events = rows.compactMap(GroupRoomEvent.init)
        #expect(
            events.map(\.kind) == [
                .user, .started(memberID: "zephyr"), .member(memberID: "zephyr"), .failed(memberID: "rook"),
            ])
        #expect(events[0].text == "@zephyr hey")
        #expect(events[3].text == "boom")
    }

    @Test func dropsDisbandedRoomsAndDefaultsMemberLabels() {
        #expect(GroupRoom(["room_id": "r", "name": "x", "members": [], "disbanded_at": 1.0]) == nil)
        let room = GroupRoom([
            "room_id": "r", "name": "Audit",
            "members": [["member_id": "default", "profile": "default", "handle": "hermes"]],
        ])
        #expect(room?.member("default")?.displayName == "hermes")
    }

    @Test func pollPagesThroughTheLogAndResumesFromTheCursor() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.poll("r")
        #expect(store.events["r"]?.map(\.seq) == [1, 2])
        #expect(client.sinceSeqs == [0, 0, 1])
        await store.poll("r")
        #expect(client.sinceSeqs.last == 2)
        #expect(store.events["r"]?.count == 2)
        #expect(store.workingRooms.contains("r"))
        #expect(store.approvals["r"]?.first?.summary == "rm -rf build")
        #expect(store.retries["r"]?.first?.taskID == "t9")
        #expect(store.blockedRooms.contains("r"))
    }

    @Test func malformedLogPageDoesNotCommitEarlierPages() async {
        let client = RoomClient()
        client.logOverrides[1] = ["events": "malformed", "cursor": 2, "has_more": false]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.poll("r")
        #expect(store.events["r", default: []].isEmpty)
        client.logOverrides = [:]
        await store.poll("r")
        #expect(store.events["r"]?.map(\.seq) == [1, 2])
    }

    @Test func overlappingPollsDoNotDuplicateEvents() async {
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, signal) = AsyncStream<Void>.makeStream()
        client.logPause = pause
        client.logStarted = signal
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let old = Task { await store.poll("r") }
        for await _ in started { break }
        await store.poll("r")
        release.yield(())
        release.finish()
        await old.value
        #expect(store.events["r"]?.map(\.seq) == [1, 2])
    }

    @Test func retryUsesTheOfferedAttemptAndRejectsStaleActions() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.poll("r")
        let action = try #require(store.retries["r"]?.first)
        await store.retry(action, in: "r")
        #expect(client.retryParams?["task_id"] as? String == "t9")
        #expect(client.retryParams?["member_id"] as? String == "zephyr")
        #expect(client.retryParams?["execution_generation"] as? Int == 3)
        let stale = try #require(
            GroupRoomRetry([
                "kind": "retry", "task_id": "t9", "member_id": "zephyr", "execution_generation": 2,
            ]))
        client.retryParams = nil
        await store.retry(stale, in: "r")
        #expect(client.retryParams == nil)
    }

    @Test func disbandRequiresAMatchingTombstone() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        await store.disband("r")
        #expect(store.rooms.contains { $0.id == "r" })
        #expect(store.errorMessage != nil)
    }

    @Test func disbandRemovesRoomOnlyAfterConfirmedRefresh() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        client.disbandResult = ["tombstone": ["room_id": "r", "disbanded_at": 1.0]]
        client.listPages = [0: ["rooms": []]]
        await store.disband("r")
        #expect(store.rooms.isEmpty)
        #expect(store.errorMessage == nil)
    }

    @Test func disbandDoesNotTreatFailedEmptyRefreshAsConfirmation() async {
        let client = RoomClient()
        client.listPages = [0: ["rooms": []]]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        client.disbandResult = ["tombstone": ["room_id": "r", "disbanded_at": 1.0]]
        client.failingMethod = "groups.list"
        await store.disband("r")
        #expect(store.errorMessage?.contains("could not be verified") == true)
    }

    @Test func longRoomsOpenAtTheTailAndLoadEarlierOnDemand() async {
        let client = RoomClient()
        client.latest = GroupChatStore.historyWindow + 1
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.poll("r")
        #expect(store.earliestLoadedSeq["r"] == 1)
        #expect(client.sinceSeqs.dropFirst().first == 1)
        let tail = store.transcript(in: "r")
        await store.loadEarlier("r")
        #expect(store.earliestLoadedSeq["r"] == 0)
        #expect(store.events["r"]?.first?.seq == 1)
        #expect(store.transcript(in: "r") !== tail)
        #expect(store.transcript(in: "r").selection("main").events.first?.seq == 1)
    }

    @Test(arguments: [false, true])
    func loadEarlierConfirmationUpdatesPreviewOnlyWhenNewer(hasNewerMessage: Bool) async throws {
        let client = RoomClient()
        client.latest = GroupChatStore.historyWindow + 1
        client.logOverrides[0] = ["events": [], "cursor": 0, "latest_seq": client.latest, "has_more": false]
        let tail: [String: Any] =
            hasNewerMessage
            ? [
                "seq": client.latest, "event_id": "newer", "kind": "message.member",
                "payload": ["member_id": "bot", "text": "newer"],
            ]
            : ["seq": client.latest, "event_id": "notice", "kind": "room.renamed", "payload": ["name": "room"]]
        client.logOverrides[1] = [
            "events": [tail], "cursor": client.latest, "latest_seq": client.latest, "has_more": false,
        ]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        #expect(store.earliestLoadedSeq["r"] == 1)
        #expect(await store.send("older send", to: "r"))
        let id = try #require(client.sent?["event_id"] as? String)
        client.logOverrides[0] = [
            "events": [["seq": 1, "event_id": id, "kind": "message.user", "payload": ["text": "older send"]]],
            "cursor": 1, "latest_seq": client.latest, "has_more": false,
        ]
        await store.loadEarlier("r")
        #expect(store.lastMessages["r"]?.text == (hasNewerMessage ? "bot: newer" : "You: older send"))
        #expect(store.lastMessages["r"]?.delivery == .confirmed)
        #expect(store.outgoingDelivery(for: id, in: "r") == nil)
        #expect(store.transcriptRows(in: "r", thread: "main").filter { $0.id == id }.count == 1)
    }

    @Test func memberTurnsSplitOnDriverPromptsAndMatchRoomReplies() {
        let rows: [[String: Any]] = [
            ["role": "user", "content": "[Discussion] ..."],
            [
                "role": "assistant", "content": "",
                "tool_calls": [["id": "c1", "function": ["name": "terminal", "arguments": "{\"command\":\"ls\"}"]]],
            ],
            ["role": "tool", "content": "a.txt"],
            ["role": "assistant", "content": "Found a.txt"],
            ["role": "user", "content": "[Discussion] ..."],
        ]
        let turns = GroupMemberTurn.turns(from: rows)
        #expect(turns.count == 2)
        #expect(turns[0].tools.map(\.name) == ["terminal"])
        #expect(turns[0].matches("Found a.txt\n"))
        #expect(turns[0].matchesDelivery("Found a.txt\n"))
        #expect(turns[1].reply == nil)
    }

    @Test func aPrefixMatchDoesNotAssociateToolDeliveriesWithAnotherRoomReply() {
        let opening = String(repeating: "The report is ready for review. ", count: 4)
        let turn = GroupMemberTurn(reply: opening + "The PDF covers the staging environment.")
        let otherReply = opening + "The PDF covers the production environment."

        #expect(turn.matches(otherReply))
        #expect(!turn.matchesDelivery(otherReply))
    }

    @Test func memberHistoryReusesIdenticalTailAndKeepsTheOpenTurn() throws {
        let tool: [String: Any] = [
            "id": 2, "role": "assistant", "tool_calls": [["name": "read_file", "input": ["path": "notes.md"]]],
        ]
        let stored = GroupMemberHistory(stored: [["id": 1, "role": "user"], tool])
        let replay = GroupMemberHistory(stored: [tool])
        #expect(stored.canRefreshTail)
        #expect(stored.replacingTail(with: replay) == stored)

        let tail = GroupMemberHistory(stored: [tool, ["id": 3, "role": "assistant", "content": "Notes reviewed."]])
        let merged = try #require(stored.replacingTail(with: tail))
        #expect(merged.turns.count == 1)
        #expect(merged.turns.first?.tools == stored.turns.first?.tools)
        #expect(merged.turns.first?.reply == "Notes reviewed.")
        #expect(stored.replacingTail(with: GroupMemberHistory(stored: [["id": 4, "role": "user"]])) == nil)
        #expect(!GroupMemberHistory(stored: [["role": "user"]]).canRefreshTail)
    }

    @Test func replyIndexMatchesTheLatestTurnWithTheSameOpening() {
        let opening = String(repeating: "The workspace report is ready. ", count: 4)
        var rows: [[String: Any]] = (0..<160).flatMap { index in
            [
                ["role": "user", "content": "Review \(index)"],
                ["role": "assistant", "content": "Result \(index)"],
            ]
        }
        for version in ["first", "second"] {
            rows += [
                ["role": "user", "content": "Review again"],
                [
                    "role": "assistant",
                    "tool_calls": [["id": version, "function": ["name": "read_file", "arguments": "{}"]]],
                ],
                ["role": "assistant", "content": opening + version],
            ]
        }
        rows.append(["role": "user", "content": "Pending"])
        let history = GroupMemberHistory(stored: rows)
        let indexed = history.turnsByReplyPrefix
        #expect(indexed.count == 161)
        for text in (0..<160).map({ " Result \($0)\n" }) + [opening, "Pending", "Unknown"] {
            #expect(indexed[GroupMemberTurn.replyPrefix(text)]?.last == history.turns.last { $0.matches(text) })
        }
        let matches = indexed[GroupMemberTurn.replyPrefix(opening)]
        #expect(matches?.last?.tools.map(\.id) == ["second"])
        #expect(matches?.last { $0.matchesDelivery(opening + "first") }?.tools.map(\.id) == ["first"])
    }

    @Test func eventsCarryTheirThreadAndSendTargetsIt() async {
        let event = GroupRoomEvent([
            "seq": 1, "event_id": "a", "kind": "message.user", "payload": ["text": "hi", "thread_id": "t-1"],
        ])
        #expect(event?.threadID == "t-1")
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.send("hello", to: "r", thread: "t-1")
        let payload = client.sent?["payload"] as? [String: Any]
        #expect(payload?["thread_id"] as? String == "t-1")
        #expect(payload?["text"] as? String == "hello")
    }

    @Test func attachmentsUploadThenRideOnTheSendManifest() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(store.supportsAttachments)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try await store.uploadAttachment(url, to: "r")
        #expect(client.uploaded?["kind"] as? String == "file")
        #expect(client.uploaded?["mime"] as? String == "text/plain")
        #expect(client.uploaded?["data_base64"] as? String == Data("hello".utf8).base64EncodedString())
        await store.send("", attachments: [file], to: "r")
        let payload = client.sent?["payload"] as? [String: Any]
        #expect((payload?["attachments"] as? [[String: Any]])?.first?["attachment_id"] as? String == "att-1")
        let echoed = GroupRoomEvent([
            "seq": 3, "kind": "message.user", "payload": ["text": "", "attachments": [file.manifest]],
        ])
        #expect(echoed?.attachments == [file])
        #expect(GroupRoomAttachment.kind(forMIME: "image/png") == "image")
        #expect(GroupRoomAttachment.kind(forMIME: "application/pdf") == "pdf")
    }

    @Test func selectedFilesReachGroupUploadAndSend() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString).txt")
        try Data("selected".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var selected: [URL] = []
        var error: String?
        GroupChatView.handleAttachmentSelection(.success([url]), upload: { selected = $0 }, report: { error = $0 })
        #expect(selected == [url])
        #expect(error == nil)
        let attachment = try await store.uploadAttachment(try #require(selected.first), to: "r")
        await store.send("draft", attachments: [attachment], to: "r")
        let payload = client.sent?["payload"] as? [String: Any]
        #expect(payload?["text"] as? String == "draft")
        #expect((payload?["attachments"] as? [[String: Any]])?.first?["attachment_id"] as? String == attachment.id)
    }

    @Test func attachFileActionOpensNativePickerAndCancelsWithoutUploading() async throws {
        let app = NSApplication.shared
        // Dismissing the picker can stop its current run loop. Give it a nested
        // loop so SwiftPM keeps running and the application's launch state stays intact.
        var pickerFinished = false
        if !app.isRunning {
            await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        started.resume()
                        while !pickerFinished {
                            CFRunLoopRunInMode(.defaultMode, 1, true)
                        }
                    }
                }
            }
        }
        defer { pickerFinished = true }
        let accessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "r", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func elements(_ element: AnyObject) -> [AnyObject] {
            [element] + (element.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
        }
        host.layoutSubtreeIfNeeded()
        let insert = try #require(
            elements(host).first { $0.accessibilityLabel?() == "Attach files or insert a snippet" })
        #expect(insert.accessibilityPerformPress?() == true)
        var attach: AnyObject?
        for _ in 0..<100 {
            attach = app.windows.flatMap { elements($0) }.first { $0.accessibilityLabel?() == "Attach File" }
            if attach != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = Set(app.windows.map(ObjectIdentifier.init))
        #expect(try #require(attach).accessibilityPerformPress?() == true)
        var panel: NSOpenPanel?
        for _ in 0..<100 {
            panel =
                (window.attachedSheet as? NSOpenPanel)
                ?? (app.windows.first { !before.contains(ObjectIdentifier($0)) && $0 is NSOpenPanel } as? NSOpenPanel)
            if panel != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let picker = try #require(panel)
        #expect(picker.allowsMultipleSelection)
        picker.cancel(nil)
        for _ in 0..<200 where picker.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!picker.isVisible)
        #expect(client.uploaded == nil)
        #expect(client.sent == nil)
        #expect(store.errorMessage == nil)
    }

    @Test(arguments: ["text file URL", "image file URL", "file URL and bitmap", "clipboard PNG", "clipboard TIFF"])
    func pastedFileUploadsAndSendsWithTheExistingGroupDraft(clipboard: String) async throws {
        _ = NSApplication.shared
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.uploadPause = pause
        defer { release.finish() }
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let png = try #require(
            Data(
                base64Encoded:
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="))
        let isImage = clipboard != "text file URL"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-\(UUID().uuidString).\(isImage ? "png" : "txt")")
        if !clipboard.hasPrefix("clipboard") {
            try (isImage ? png : Data("pasted".utf8)).write(to: url)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "r", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func findEditor(_ view: NSView) -> ComposerInputTextView? {
            if let editor = view as? ComposerInputTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        let editor = try #require(findEditor(host))
        window.makeFirstResponder(editor)
        editor.insertText("Keep draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        let otherHost = NSHostingView(rootView: view)
        let otherWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        otherWindow.contentView = otherHost
        otherWindow.orderFrontRegardless()
        defer { otherWindow.orderOut(nil) }
        otherHost.layoutSubtreeIfNeeded()
        let otherEditor = try #require(findEditor(otherHost))
        let submitFromOther = try #require(otherEditor.onSubmit)
        try withTestClipboard { pasteboard in
            if clipboard.hasPrefix("clipboard") {
                let data = clipboard == "clipboard TIFF" ? try #require(NSImage(data: png)?.tiffRepresentation) : png
                #expect(pasteboard.setData(data, forType: clipboard == "clipboard TIFF" ? .tiff : .png))
                #expect(AttachmentPopoverFileSelection.fileURLs(from: pasteboard).isEmpty)
            } else if clipboard == "file URL and bitmap" {
                let item = NSPasteboardItem()
                #expect(item.setString(url.absoluteString, forType: .fileURL))
                #expect(item.setData(png, forType: .png))
                #expect(pasteboard.writeObjects([item]))
            } else {
                #expect(pasteboard.writeObjects([url as NSURL]))
            }
            let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
            #expect(editor.validateUserInterfaceItem(pasteItem))
            editor.paste(nil)
        }
        submitFromOther()
        #expect(store.composerDrafts["r"]?.uploadingCount == 1)
        #expect(store.composerDrafts["r"]?.text == "Keep draft")
        await Task.yield()
        #expect(client.sendCount == 0)
        for _ in 0..<200 where client.uploaded == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.composerDrafts["r"]?.uploadingCount == 1)
        submitFromOther()
        await Task.yield()
        #expect(client.sendCount == 0)
        release.yield(())
        let name = try #require(client.uploaded?["name"] as? String)
        if clipboard.hasPrefix("clipboard") {
            #expect(name.hasSuffix(".png"))
        } else {
            #expect(name == url.lastPathComponent)
        }
        #expect(client.uploaded?["kind"] as? String == (isImage ? "image" : "file"))
        if isImage { #expect(client.uploaded?["mime"] as? String == "image/png") }
        let encoded = try #require(client.uploaded?["data_base64"] as? String)
        let uploadedData = try #require(Data(base64Encoded: encoded))
        if clipboard == "clipboard TIFF" {
            #expect(uploadedData.starts(with: png.prefix(8)))
            #expect(NSImage(data: uploadedData) != nil)
        } else {
            #expect(uploadedData == (isImage ? png : Data("pasted".utf8)))
        }
        #expect(client.uploaded?["room_id"] as? String == "r")
        for _ in 0..<200 where client.sent == nil { try await Task.sleep(for: .milliseconds(10)) }
        let payload = try #require(client.sent?["payload"] as? [String: Any])
        #expect(client.sendCount == 1)
        #expect(payload["text"] as? String == "Keep draft")
        let manifest = try #require((payload["attachments"] as? [[String: Any]])?.first)
        #expect(manifest["attachment_id"] as? String == "att-1")
        #expect(manifest["name"] as? String == name)
    }

    @Test(arguments: ["bad PNG", "unsupported", "refused", "text", "text and bitmap", "text and bitmap single"])
    func groupImagePasteFailureKeepsDraftOrTextRemainsNative(scenario: String) async throws {
        _ = NSApplication.shared
        let client = RoomClient()
        client.supportsAttachments = scenario != "unsupported"
        if scenario == "refused" { client.failingMethod = "groups.attachment.upload" }
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let existing = GroupRoomAttachment(
            id: "existing", kind: "file", name: "existing.txt", mime: "text/plain", size: 1)
        store.composerDrafts["r", default: GroupComposerDraft()].attachments = [existing]
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "r", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func findEditor(_ view: NSView) -> ComposerInputTextView? {
            if let editor = view as? ComposerInputTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        let editor = try #require(findEditor(host))
        window.makeFirstResponder(editor)
        editor.insertText("Keep draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        let text = scenario == "text and bitmap single" ? "hello" : "hello world"
        try withTestClipboard { pasteboard in
            let item = NSPasteboardItem()
            if scenario.hasPrefix("text") { #expect(item.setString(text, forType: .string)) }
            if scenario != "text" {
                let png = try #require(
                    Data(
                        base64Encoded:
                            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
                    ))
                #expect(item.setData(scenario == "bad PNG" ? Data("bad".utf8) : png, forType: .png))
            }
            #expect(pasteboard.writeObjects([item]))
            editor.paste(nil)
        }
        if scenario.hasPrefix("text") {
            #expect(editor.string == "Keep draft" + text)
            #expect(store.errorMessage == nil)
        } else {
            for _ in 0..<200 where store.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(editor.string == "Keep draft")
            let error = try #require(store.errorMessage)
            switch scenario {
            case "bad PNG": #expect(error.contains("could not be read"))
            case "unsupported": #expect(error.contains("does not support"))
            default: #expect(error.contains("refused"))
            }
        }
        #expect(client.uploaded == nil)
        #expect(client.uploadAttempts == (scenario == "refused" ? 1 : 0))
        #expect(store.composerDrafts["r"]?.attachments == [existing])
        #expect(store.composerDrafts["r"]?.uploadingCount == 0)
        if scenario == "refused" {
            editor.onSubmit?()
            for _ in 0..<200 where client.sent == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(client.sent != nil)
        }
    }

    @Test func pastingAFileWithoutGatewaySupportKeepsDraftAndReportsError() async throws {
        _ = NSApplication.shared
        let client = RoomClient()
        client.supportsAttachments = false
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "r", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func findEditor(_ view: NSView) -> ComposerInputTextView? {
            if let editor = view as? ComposerInputTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        let editor = try #require(findEditor(host))
        window.makeFirstResponder(editor)
        editor.insertText("Keep draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        withTestClipboard { pasteboard in
            #expect(pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/group-file.txt") as NSURL]))
            let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
            #expect(editor.validateUserInterfaceItem(pasteItem))
            editor.paste(nil)
        }
        #expect(editor.string == "Keep draft")
        #expect(client.uploaded == nil)
        #expect(store.errorMessage == "This gateway does not support group file attachments.")
    }

    @Test func failedAttachmentSendReportsFailure() async {
        let client = RoomClient()
        client.failingMethod = "groups.send"
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let file = GroupRoomAttachment(id: "a", kind: "file", name: "file.txt", mime: "text/plain", size: 5)
        #expect(!(await store.send("draft", attachments: [file], to: "r")))
        #expect(store.errorMessage?.contains("Couldn't send:") == true)
    }

    @Test(arguments: [false, true])
    func attachmentSendKeepsNewerDraftAfterRoomUnmount(success: Bool) async throws {
        let app = NSApplication.shared
        let accessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.sendPause = pause
        client.failSendAfterPause = !success
        client.receiptVariant = "exact"
        defer { release.finish() }
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString).txt")
        try Data("pasted".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let view = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "r", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func findEditor(_ view: NSView) -> ComposerInputTextView? {
            if let editor = view as? ComposerInputTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        func elements(_ element: AnyObject) -> [AnyObject] {
            [element] + (element.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
        }
        func hasAttachment() -> Bool {
            elements(host).contains { $0.accessibilityLabel?() == "Remove \(url.lastPathComponent)" }
        }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(findEditor(host))
        window.makeFirstResponder(editor)
        editor.insertText("Keep draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        withTestClipboard { pasteboard in
            #expect(pasteboard.writeObjects([url as NSURL]))
            editor.paste(nil)
        }
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            if hasAttachment() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(hasAttachment())
        editor.onSubmit?()
        for _ in 0..<200 where client.sendCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(client.sendCount == 1)
        if success {
            editor.insertText("Keep draft", replacementRange: NSRange(location: 0, length: 10))
        } else {
            editor.insertText(" newer", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let otherRoom = GroupChatView(
            store: store, botMode: BotModeModel(), roomID: "other", toolbar: { title, _ in title }, onDisbanded: {}
        ).environment(\.dockHostVisible, false).frame(width: 420, height: 500)
        window.contentView = NSHostingView(rootView: otherRoom)
        release.yield(())
        for _ in 0..<200 where store.composerDrafts["r"]?.submitting == true {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.composerDrafts["r"]?.submitting == false)
        let reopened = NSHostingView(rootView: view)
        window.contentView = reopened
        reopened.layoutSubtreeIfNeeded()
        let reopenedEditor = try #require(findEditor(reopened))
        #expect(reopenedEditor.string == (success ? "Keep draft" : "Keep draft newer"))
        let restoredChip = elements(reopened).contains { $0.accessibilityLabel?() == "Remove \(url.lastPathComponent)" }
        #expect(restoredChip == !success)
        if !success { #expect(store.errorMessage?.contains("Couldn't send:") == true) }
    }

    @Test func imageAttachmentsDownloadOnceAndRefusalsStayNamedRows() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let image = GroupRoomAttachment(id: "img", kind: "image", name: "shot.png", mime: "image/png", size: 70)
        await store.loadImage(image, event: "e-1", in: "r")
        await store.loadImage(image, event: "e-1", in: "r")
        #expect(store.attachmentImages["r"]?["img"] != nil)
        #expect(client.downloads == 1)
        let refused = GroupRoomAttachment(id: "gone", kind: "image", name: "x.png", mime: "image/png", size: 1)
        await store.loadImage(refused, event: "other", in: "r")
        await store.loadImage(refused, event: "other", in: "r")
        #expect(store.attachmentImages["r"]?["gone"] == nil)
        #expect(client.downloads == 2)
        let file = GroupRoomAttachment(id: "doc", kind: "file", name: "a.txt", mime: "text/plain", size: 1)
        await store.loadImage(file, event: "e-1", in: "r")
        #expect(client.downloads == 2)
    }

    @Test func roomHistoryAndImagesReleaseAfterItsLastVisibleReaderCloses() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        store.setViewing("r", true)
        await store.poll("r")
        let image = GroupRoomAttachment(id: "img", kind: "image", name: "shot.png", mime: "image/png", size: 70)
        await store.loadImage(image, event: "e-1", in: "r")
        await store.loadImage(image, event: "e-1", in: "other")
        store.setViewing("r", false)
        #expect(store.events["r"]?.isEmpty == false)
        #expect(store.attachmentImages["r"]?["img"] != nil)
        weak var history = store.transcript(in: "r")
        #expect(history != nil)
        store.setViewing("r", false)
        #expect(history == nil)
        #expect(store.transcriptRows(in: "r", thread: "main").last?.text == "m2")
        #expect(store.events["r"] == nil)
        #expect(store.attachmentImages["r"] == nil)
        #expect(store.attachmentImages["other"]?["img"] != nil)
        store.setViewing("r", true)
        await store.poll("r")
        await store.loadImage(image, event: "e-1", in: "r")
        #expect(store.events["r"]?.isEmpty == false)
        #expect(store.attachmentImages["r"]?["img"] != nil)
        #expect(client.downloads == 3)
    }

    @Test func visiblePanesShareOneRoomPollUntilTheLastReaderLeaves() async throws {
        let client = RoomClient()
        client.listPages = [0: ["rooms": []]]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.statePause = pause
        let before = client.stateRequests
        let first = Task { await store.watchRoom("r") }
        let second = Task { await store.watchRoom("r") }
        defer {
            first.cancel()
            second.cancel()
            release.finish()
        }
        for _ in 0..<200 where client.stateRequests == before {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(client.stateRequests == before + 1)
        first.cancel()
        await first.value
        #expect(store.events["r"]?.count == 2)

        client.statePause = nil
        release.finish()
        for _ in 0..<400 where client.stateRequests == before + 1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(client.stateRequests == before + 2)
        second.cancel()
        await second.value
        #expect(store.events["r"] == nil)
    }

    @Test func sendFinishingAfterLastReaderLeavesRefreshesStatusWithoutRestoringHistory() async {
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.sendPause = pause
        client.sendStarted = didStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        #expect(store.events["r"]?.isEmpty == false)

        let send = Task { await store.send("hello", to: "r") }
        for await _ in started { break }
        store.setViewing("r", false)
        client.latest = 3
        client.logOverrides[2] = [
            "events": [
                [
                    "seq": 3, "event_id": client.inFlightSend?["event_id"] ?? "", "kind": "message.user",
                    "payload": ["text": "m3"],
                ]
            ],
            "cursor": 3, "latest_seq": 3, "has_more": false,
        ]
        release.yield(())
        #expect(await send.value)
        #expect(store.events["r"] == nil)
        #expect(store.earliestLoadedSeq["r"] == nil)
        #expect(store.lastMessages["r"]?.text == "You: m3")
        #expect(store.workingRooms.contains("r"))
    }

    @Test(arguments: [false, true])
    func outgoingGroupMessageRemainsVisibleUntilDelivery(fails: Bool) async {
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.sendPause = pause
        client.sendStarted = didStart
        client.failSendAfterPause = fails
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        store.setViewing("r", true)
        await store.poll("r")

        let text = "Check the draft"
        let send = Task { await store.send(text, to: "r", thread: "topic") }
        for await _ in started { break }
        #expect(store.pendingRooms.contains("r"))
        #expect(store.transcriptRows(in: "r", thread: "topic").contains { $0.text == text })
        #expect(store.transcriptRows(in: "r", thread: "main").allSatisfy { $0.text != text })
        #expect(store.events["r"]?.allSatisfy { $0.text != text } == true)
        #expect(store.lastMessages["r"]?.text.contains(text) == true)
        #expect(store.lastMessages["r"]?.delivery == .pending)
        #expect(client.sendCount == 1)

        release.yield(())
        release.finish()
        #expect(await send.value == !fails)
        #expect(!store.pendingRooms.contains("r"))
        #expect(store.transcriptRows(in: "r", thread: "topic").contains { $0.text == text })
        #expect(store.lastMessages["r"]?.text.contains(text) == true)
        #expect(store.lastMessages["r"]?.delivery == (fails ? .failed : .pending))
        if fails { #expect(store.errorMessage?.contains("refused") == true) }
    }

    @Test(arguments: ["exact", "echo", "event", "thread"])
    func outgoingGroupMessageReceiptRequiresExactIdentity(variant: String) async {
        let client = RoomClient()
        client.receiptVariant = variant
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        #expect(await store.send("receipt", to: "r", thread: "topic"))
        #expect(store.lastMessages["r"]?.delivery == (variant == "exact" ? .confirmed : .pending))
        #expect(store.transcriptRows(in: "r", thread: "topic").filter { $0.text == "receipt" }.count == 1)
    }

    @Test func outgoingGroupMessageReplayBeforeLateFailureWinsAndDoesNotDuplicate() async throws {
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.sendPause = pause
        client.sendStarted = didStart
        client.failSendAfterPause = true
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        let send = Task { await store.send("same text", to: "r", thread: "topic") }
        for await _ in started { break }
        let id = try #require(client.inFlightSend?["event_id"] as? String)
        client.latest = 3
        client.logOverrides[2] = [
            "events": [
                [
                    "seq": 3, "event_id": "other", "kind": "message.user",
                    "payload": ["text": "same text", "thread_id": "topic"],
                ]
            ],
            "cursor": 3, "latest_seq": 3, "has_more": false,
        ]
        await store.poll("r")
        #expect(store.outgoingDelivery(for: id, in: "r") == .pending)
        #expect(store.transcriptRows(in: "r", thread: "topic").filter { $0.text == "same text" }.count == 2)
        let replayID = "user:" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        client.latest = 4
        client.logOverrides[3] = [
            "events": [
                [
                    "seq": 4, "event_id": replayID, "kind": "message.user",
                    "payload": ["text": "same text", "thread_id": "topic"],
                ]
            ],
            "cursor": 4, "latest_seq": 4, "has_more": false,
        ]
        await store.poll("r")
        await store.poll("r")
        #expect(store.transcriptRows(in: "r", thread: "topic").filter { $0.id == replayID }.count == 1)
        #expect(store.outgoingDelivery(for: id, in: "r") == nil)
        release.yield(())
        release.finish()
        #expect(await send.value)
        #expect(store.errorMessage == nil)
        #expect(store.transcriptRows(in: "r", thread: "topic").filter { $0.id == replayID }.count == 1)
    }

    @Test func outgoingGroupMessageOlderFailureDoesNotReplaceNewerCanonicalPreview() async throws {
        let client = RoomClient()
        client.failSendAfterPause = true
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        #expect(!(await store.send("earlier", to: "r")))
        client.failSendAfterPause = false
        #expect(await store.send("newer", to: "r"))
        let id = try #require(client.sent?["event_id"] as? String)
        client.latest = 3
        client.logOverrides[2] = [
            "events": [
                [
                    "seq": 3, "event_id": id, "kind": "message.user", "created_at": 1.0,
                    "payload": ["text": "newer"],
                ]
            ],
            "cursor": 3, "latest_seq": 3, "has_more": false,
        ]
        await store.poll("r")
        #expect(store.lastMessages["r"]?.text == "You: newer")
        client.listedSeq = 3
        client.logOverrides[0] = client.logOverrides[2]
        await store.refreshRooms()
        #expect(store.lastMessages["r"]?.text == "You: newer")
        #expect(store.transcriptRows(in: "r", thread: "main").contains { $0.text == "earlier" })
    }

    @Test(arguments: [false, true])
    func outgoingGroupMessageOlderFailureDoesNotReplaceReply(samePage: Bool) async throws {
        let client = RoomClient()
        client.failSendAfterPause = true
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        #expect(!(await store.send("earlier", to: "r")))
        client.failSendAfterPause = false
        #expect(await store.send("newer", to: "r"))
        let id = try #require(client.sent?["event_id"] as? String)
        let sent: [String: Any] = [
            "seq": 3, "event_id": id, "kind": "message.user", "created_at": 1.0,
            "payload": ["text": "newer"],
        ]
        let reply: [String: Any] = [
            "seq": 4, "event_id": "reply", "kind": "message.member", "created_at": 2.0,
            "payload": ["member_id": "bot", "text": "reply"],
        ]
        client.latest = samePage ? 4 : 3
        client.logOverrides[2] = [
            "events": samePage ? [sent, reply] : [sent],
            "cursor": client.latest, "latest_seq": client.latest, "has_more": false,
        ]
        await store.poll("r")
        if !samePage {
            client.latest = 4
            client.logOverrides[3] = [
                "events": [reply], "cursor": 4, "latest_seq": 4, "has_more": false,
            ]
            await store.poll("r")
        }
        #expect(store.lastMessages["r"]?.text == "bot: reply")
        let rows = store.transcriptRows(in: "r", thread: "main")
        #expect(
            rows.filter { ["earlier", "newer", "reply"].contains($0.text) }.map(\.text)
                == ["earlier", "newer", "reply"]
        )
    }

    @Test func outgoingGroupMessageAttachmentPreviewSurvivesReplay() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        store.setViewing("r", true)
        await store.poll("r")
        let attachment = GroupRoomAttachment(id: "file-1", kind: "file", name: "notes.txt", mime: "text/plain", size: 1)
        #expect(await store.send("", attachments: [attachment], to: "r"))
        let id = try #require(client.sent?["event_id"] as? String)
        client.latest = 3
        client.logOverrides[2] = [
            "events": [
                [
                    "seq": 3, "event_id": id, "kind": "message.user",
                    "payload": ["text": "", "attachments": [attachment.manifest]],
                ]
            ],
            "cursor": 3, "latest_seq": 3, "has_more": false,
        ]
        await store.poll("r")
        #expect(store.lastMessages["r"]?.text == "You: notes.txt")
        #expect(store.lastMessages["r"]?.delivery == .confirmed)
        #expect(store.outgoingDelivery(for: id, in: "r") == nil)
        #expect(store.transcriptRows(in: "r", thread: "main").filter { $0.id == id }.count == 1)
    }

    @Test func stopRemainsAvailableWhileSendIsPending() async {
        let client = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.sendPause = pause
        client.sendStarted = didStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let task = Task { await store.send("hello", to: "r") }
        for await _ in started { break }
        #expect(store.pendingRooms.contains("r"))
        #expect(store.sendingRooms.contains("r"))
        await store.send("duplicate", to: "r")
        await store.stop("r")
        #expect(client.sendCount == 1)
        #expect(client.stopCount == 1)
        #expect(store.pendingRooms.contains("r"))
        release.yield(())
        release.finish()
        await task.value
        #expect(store.pendingRooms.isEmpty)
        #expect(store.sendingRooms.isEmpty)
    }

    @Test func oldRenameCompletionCannotClearNewSendOrRefreshNewBinding() async {
        let old = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        old.renamePause = pause
        old.renameStarted = didStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: old)
        let rename = Task { await store.rename("r", to: "old") }
        for await _ in started { break }
        let replacement = RoomClient()
        let (newPause, newRelease) = AsyncStream<Void>.makeStream()
        let (newStarted, newDidStart) = AsyncStream<Void>.makeStream()
        replacement.sendPause = newPause
        replacement.sendStarted = newDidStart
        store.bind(to: replacement)
        let send = Task { await store.send("new", to: "r") }
        for await _ in newStarted { break }
        release.yield(())
        release.finish()
        await rename.value
        #expect(store.pendingRooms.contains("r"))
        newRelease.yield(())
        newRelease.finish()
        await send.value
    }

    @Test func oldStateResponseCannotUpdateNewBinding() async {
        let old = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        old.statePause = pause
        old.stateStarted = didStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: old)
        let polling = Task { await store.poll("r") }
        for await _ in started { break }
        let replacement = RoomClient()
        store.bind(to: replacement)
        await store.refreshRooms()
        release.yield(())
        release.finish()
        await polling.value
        #expect(!store.workingRooms.contains("r"))
        #expect(store.retries["r"] == nil)
    }

    @Test func oldSendCompletionCannotClearNewBindingPendingState() async {
        let old = RoomClient()
        let (oldPause, oldRelease) = AsyncStream<Void>.makeStream()
        let (oldStarted, oldDidStart) = AsyncStream<Void>.makeStream()
        old.sendPause = oldPause
        old.sendStarted = oldDidStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: old)
        let oldSend = Task { await store.send("old", to: "r") }
        for await _ in oldStarted { break }
        let replacement = RoomClient()
        let (newPause, newRelease) = AsyncStream<Void>.makeStream()
        let (newStarted, newDidStart) = AsyncStream<Void>.makeStream()
        replacement.sendPause = newPause
        replacement.sendStarted = newDidStart
        store.bind(to: replacement)
        let newSend = Task { await store.send("new", to: "r") }
        for await _ in newStarted { break }
        oldRelease.yield(())
        oldRelease.finish()
        await oldSend.value
        #expect(store.pendingRooms.contains("r"))
        #expect(!store.workingRooms.contains("r"))
        newRelease.yield(())
        newRelease.finish()
        await newSend.value
        #expect(store.pendingRooms.isEmpty)
    }

    @Test func roomListCollectsAllPagesAndKeepsPreviousOnInvalidCursor() async {
        let client = RoomClient()
        client.listPages = [
            0: ["rooms": [["room_id": "r", "members": []]], "next_offset": 1],
            1: ["rooms": [["room_id": "s", "members": []]], "next_offset": NSNull()],
        ]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(store.rooms.map(\.id) == ["r", "s"])
        client.listPages = [0: ["rooms": [], "next_offset": 0]]
        await store.refreshRooms()
        #expect(store.rooms.map(\.id) == ["r", "s"])
    }

    @Test func malformedRoomRowDoesNotReplaceValidList() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(store.rooms.map(\.id) == ["r"])
        client.listPages = [0: ["rooms": [["name": "missing identity"]]]]
        await store.refreshRooms()
        #expect(store.rooms.map(\.id) == ["r"])
    }

    @Test func remoteMemberNeverLooksUpLocalSession() async {
        let client = RoomClient()
        client.listPages = [
            0: [
                "rooms": [
                    [
                        "room_id": "r",
                        "members": [
                            ["member_id": "peer", "profile": "same-name", "target": ["kind": "peer"]]
                        ],
                    ]
                ]
            ]
        ]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        await store.poll("r")
        #expect(client.sessionListCount == 0)
    }

    @Test func oldRoomListResponseCannotReplaceNewBinding() async {
        let old = RoomClient()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        old.listPause = pause
        old.listStarted = didStart
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: old)
        for await _ in started { break }
        let replacement = RoomClient()
        replacement.listPages = [0: ["rooms": [["room_id": "new", "members": []]]]]
        store.bind(to: replacement)
        await store.refreshRooms()
        release.yield(())
        release.finish()
        await Task.yield()
        #expect(store.rooms.map(\.id) == ["new"])
    }

    @Test func olderRefreshCannotReplaceNewerSnapshotOnSameBinding() async {
        let client = RoomClient()
        client.listPages = [0: ["rooms": [["room_id": "old", "members": []]]]]
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let store = GroupChatStore(defaults: freshDefaults())
        let (initial, initialStarted) = AsyncStream<Void>.makeStream()
        client.listStarted = initialStarted
        store.bind(to: client)
        for await _ in initial { break }
        await store.refreshRooms()
        client.listPause = pause
        client.listStarted = didStart
        let oldRefresh = Task { await store.refreshRooms() }
        for await _ in started { break }
        client.listPages = [0: ["rooms": [["room_id": "new", "members": []]]]]
        await store.refreshRooms()
        release.yield(())
        release.finish()
        _ = await oldRefresh.value
        #expect(store.rooms.map(\.id) == ["new"])
    }

    @Test func roomsStartReadAndTurnUnreadOnLaterActivity() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(store.rooms.first.map(store.isUnread) == false)
        client.listedSeq = 9
        await store.refreshRooms()
        #expect(store.rooms.first.map(store.isUnread) == true)
        store.markSeen("r", through: 9)
        #expect(store.rooms.first.map(store.isUnread) == false)
    }

    @Test func backgroundPollDoesNotMarkRoomRead() async {
        let client = RoomClient()
        client.listedSeq = 0
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        client.listedSeq = 2
        await store.refreshRooms()
        #expect(store.rooms.first.map(store.isUnread) == true)
        await store.poll("r")
        #expect(store.rooms.first.map(store.isUnread) == true)
    }

    @Test func rebindingDoesNotReuseUnverifiedRoomReadMarkers() async {
        let defaults = freshDefaults()
        defaults.set(["r": 42], forKey: "groupChat.seenSeq")
        let store = GroupChatStore(defaults: defaults)
        let first = RoomClient()
        store.bind(to: first)
        store.markSeen("r", through: 50)
        store.bind(to: RoomClient())
        #expect(store.seenSeq["r"] == nil)
        #expect((defaults.dictionary(forKey: "groupChat.seenSeq")?["r"] as? Int) == 42)
    }

    @Test func roomLinkInviteRoundTripsIntoAPeerSeatAndRegisters() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        let requestCode = RoomLinkCode.encode(
            RemoteMemberRequest(roomID: "r", homeInstallID: "home", memberID: "peer-1", handle: "kite"))
        let request = try #require(RoomLinkCode.decode(RemoteMemberRequest.self, from: " \(requestCode)\n"))
        let bot = BotSummary(
            id: "kite", name: "Kite", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let inviteCode = try #require(await store.invite(request, bot: bot))
        #expect(client.invited?["authority_epoch"] as? Int == 1)
        let invite = try #require(RoomLinkCode.decode(RemoteMemberInvite.self, from: inviteCode))
        let target = invite.rosterRow["target"] as? [String: Any]
        #expect(target?["kind"] as? String == "peer")
        #expect(target?["capability_digest"] as? String == "abc")
        #expect(target?["installation_id"] as? String == "far")

        let local = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        guard
            case .complete(let roomID) = await store.create(
                name: "Mixed", bots: [local], remote: [invite], roomID: "r")
        else {
            Issue.record("Expected a completed room")
            return
        }
        #expect(roomID == "r")
        #expect(client.registered?["target_url"] as? String == "https://far.example/roomlink")
        #expect((client.registered?["catalog"] as? [String: Any])?["catalog_digest"] as? String == "abc")
    }

    @Test func roomListCarriesTheNewestMessageAsAPreview() async {
        let client = RoomClient()
        client.latest = 1
        client.listedSeq = 1
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(store.lastMessages["r"]?.text == "You: m1")
        #expect(store.events["r"] == nil)
        #expect(store.transcriptRows(in: "r", thread: "main").first?.text == "m1")
        let calls = client.sinceSeqs.count
        await store.refreshRooms()
        #expect(client.sinceSeqs.count == calls, "unchanged rooms are not re-read")
        store.bind(to: RoomClient())
        #expect(store.transcriptRows(in: "r", thread: "main").isEmpty)
    }

    @Test func roomPreviewsBoundRowsRoomsAndText() {
        var cache = GroupRoomPreviews()
        let events = (1...40).map { GroupRoomEvent(id: String($0), seq: $0, kind: .user, text: "row") }
        for index in 0...8 { cache.remember(events, in: String(index)) }
        #expect(cache.rows(in: "0", thread: "main").isEmpty)
        #expect(cache.rows(in: "8", thread: "main").map(\.seq) == Array(17...40))
        let huge = GroupRoomEvent(id: "large", seq: 41, kind: .user, text: String(repeating: "x", count: 131073))
        cache.remember([huge], in: "8")
        #expect(cache.rows(in: "8", thread: "main").isEmpty)
    }

    @Test func unchangedRoomPollingDoesNotWakeOtherOpenRooms() async {
        let client = RoomClient()
        client.logOverrides[0] = [
            "events": [
                [
                    "seq": 2, "event_id": "e2", "kind": "message.member",
                    "payload": ["member_id": "m", "text": "Finished"],
                ]
            ],
            "cursor": 2, "latest_seq": 2, "has_more": false,
        ]
        client.stateOverride = ["room": ["latest_seq": 2], "driver_status": ["working": false]]
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        await store.poll("r", markRead: true)
        #expect(store.completedRooms.contains("r"))
        #expect(store.roomRunStatus["r"] == false)

        var publications = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        await store.refreshRooms()
        await store.poll("r", markRead: true)
        #expect(publications == 0)

        client.stateOverride = ["room": ["latest_seq": 2], "driver_status": ["working": true]]
        await store.poll("r", markRead: true)
        #expect(publications > 0)
        #expect(!store.completedRooms.contains("r"))
        #expect(store.workingRooms.contains("r"))

        publications = 0
        await store.poll("r", markRead: true)
        #expect(publications == 0)
    }

    @Test func sidebarRowUpdatesOnlyWhenItsReplyingMembersChange() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        func status(member: String, at: Double) -> [String: Any] {
            [
                "room": ["latest_seq": 2],
                "driver_status": [
                    "working": true,
                    "member_activity": [
                        ["member_id": member, "status": "running", "thread_id": "main", "progress_at": at]
                    ],
                ],
            ]
        }
        client.stateOverride = status(member: "a", at: 10)
        await store.poll("r")
        var updates = 0
        let observer = store.sidebarRowChanges("r").sink { updates += 1 }
        defer { observer.cancel() }
        let activity = store.memberActivity["r"]
        client.stateOverride = status(member: "a", at: 20)
        await store.poll("r")
        #expect(store.memberActivity["r"] != activity)
        #expect(updates == 0)
        client.stateOverride = status(member: "b", at: 30)
        await store.poll("r")
        #expect(store.replyingMemberIDs(in: "r") == ["b"])
        #expect(updates == 1)
    }

    @Test func memberRepliesPostABannerOnlyAfterTheFirstSighting() async {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        var posted: [String] = []
        store.replyNotifier = { _, event in posted.append(event.id) }
        await store.refreshRooms()
        await store.poll("r")
        #expect(posted.isEmpty)
        client.latest = 3
        client.logOverrides[2] = [
            "events": [
                [
                    "seq": 3, "event_id": "e3", "kind": "message.member",
                    "payload": ["member_id": "m", "text": "done"],
                ]
            ],
            "cursor": 3, "latest_seq": 3, "has_more": false,
        ]
        await store.poll("r")
        await store.poll("r")
        #expect(posted == ["e3"])
    }

    @Test func listsExistingRoomsWhileTheAdvertisedDriverIsUnavailable() async {
        let client = RoomClient()
        client.driver = false
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        #expect(!store.isAvailable)
        #expect(!store.supportsAttachments)
        #expect(store.rooms.map(\.id) == ["r"])
        client.driver = true
        await store.refreshRooms()
        #expect(store.isAvailable)
        #expect(store.rooms.map(\.id) == ["r"])
        store.invalidateConnection()
        #expect(!store.isAvailable)
        #expect(store.rooms.map(\.id) == ["r"])
        await store.refreshRooms()
        #expect(store.isAvailable)
    }

    @Test func openRoomRestoresFileAttachmentsWithoutTheSidebarAfterReconnect() async throws {
        let client = RoomClient()
        let store = GroupChatStore(defaults: freshDefaults())
        store.bind(to: client)
        await store.refreshRooms()
        try #require(store.supportsAttachments)

        store.invalidateConnection()
        #expect(!store.supportsAttachments)
        let viewer = Task { await store.watchRoom("r") }
        defer { viewer.cancel() }
        for _ in 0..<200 where !store.supportsAttachments {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(store.supportsAttachments)
        #expect(store.isAvailable)
        viewer.cancel()
        await viewer.value
    }
}

@MainActor
private final class RoomClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var supportsAttachments = true
    var supportsMemberEditing = false
    var listedRoom: [String: Any]?
    private(set) var memberEdit: [String: Any]?
    private(set) var groupCreateCount = 0
    var failSendAfterPause = false
    var receiptVariant: String?
    var sendPause: AsyncStream<Void>?
    var sendStarted: AsyncStream<Void>.Continuation?
    var uploadPause: AsyncStream<Void>?
    var renamePause: AsyncStream<Void>?
    var renameStarted: AsyncStream<Void>.Continuation?
    var sendCount = 0
    var inFlightSend: [String: Any]?
    var stopCount = 0
    var sessionListCount = 0
    var driver = true
    var latest = 2
    var listedSeq = 2
    var failingMethod: String?
    var retryParams: [String: Any]?
    var listPages: [Int: [String: Any]]?
    var listPause: AsyncStream<Void>?
    var listStarted: AsyncStream<Void>.Continuation?
    var statePause: AsyncStream<Void>?
    var stateStarted: AsyncStream<Void>.Continuation?
    private(set) var stateRequests = 0
    var stateOverride: [String: Any]?
    var disbandResult: [String: Any] = [:]
    var logOverrides: [Int: [String: Any]] = [:]
    var logPause: AsyncStream<Void>?
    var logStarted: AsyncStream<Void>.Continuation?
    private(set) var sinceSeqs: [Int] = []
    private(set) var sent: [String: Any]?
    private(set) var uploaded: [String: Any]?
    private(set) var uploadAttempts = 0
    private(set) var invited: [String: Any]?
    private(set) var registered: [String: Any]?
    private(set) var downloads = 0

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "groups.attachment.upload" { uploadAttempts += 1 }
        if method == failingMethod { throw HermesGateway.GatewayError.httpRefused(500, "refused") }
        switch method {
        case "session.list":
            sessionListCount += 1
            return [:]
        case "groups.capabilities":
            var methods = ["groups.list", "groups.send"]
            if supportsAttachments { methods.append("groups.attachment.upload") }
            if supportsMemberEditing { methods.append("groups.members.update") }
            return ["driver": driver, "methods": methods]
        case "groups.attachment.download":
            downloads += 1
            guard params["event_id"] as? String == "e-1" else { throw HermesGateway.GatewayError.httpRefused(404, "") }
            // A 1×1 PNG.
            return [
                "data_base64":
                    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
            ]
        case "groups.attachment.upload":
            uploaded = params
            if let uploadPause {
                for await _ in uploadPause { break }
            }
            return [
                "attachment_id": "att-1", "kind": params["kind"] ?? "", "name": params["name"] ?? "",
                "mime": params["mime"] ?? "", "size": 5,
            ]
        case "groups.list":
            let result: [String: Any]
            if let listPages {
                result = listPages[params["offset"] as? Int ?? 0] ?? [:]
            } else {
                let room = listedRoom ?? ["room_id": "r", "name": "Audit", "members": [], "latest_seq": listedSeq]
                result = ["rooms": [room]]
            }
            listStarted?.yield(())
            if let listPause {
                self.listPause = nil
                for await _ in listPause { break }
            }
            return result
        case "groups.stop":
            stopCount += 1
            return [:]
        case "groups.rename":
            if let renamePause {
                renameStarted?.yield(())
                for await _ in renamePause { break }
            }
            return [:]
        case "groups.members.update":
            memberEdit = params
            listedRoom?["members"] = params["members"]
            listedRoom?["revision"] = 5
            listedRoom?["latest_seq"] = 3
            return ["room": listedRoom ?? [:]]
        case "groups.retry":
            retryParams = params
            return [:]
        case "groups.disband":
            return disbandResult
        case "groups.send":
            sendCount += 1
            inFlightSend = params
            if let sendPause {
                sendStarted?.yield(())
                for await _ in sendPause { break }
            }
            if failSendAfterPause { throw HermesGateway.GatewayError.httpRefused(500, "refused") }
            sent = params
            if let receiptVariant, let id = params["event_id"] as? String {
                var payload = params["payload"] as? [String: Any] ?? [:]
                if receiptVariant == "thread" { payload["thread_id"] = "other" }
                return [
                    "accepted": true, "client_event_id": receiptVariant == "echo" ? "other" : id,
                    "event": [
                        "seq": 3, "event_id": receiptVariant == "event" ? "other" : id,
                        "kind": "message.user", "payload": payload,
                    ],
                ]
            }
            return [:]
        case "groups.create":
            groupCreateCount += 1
            return ["room": params]
        case "groups.peer.invite":
            invited = params
            return [
                "grant": "g", "target_profile": "kite",
                "catalog": ["installation_id": "far", "catalog_digest": "abc"],
                "endpoint": ["available": true, "url": "https://far.example/roomlink"],
            ]
        case "groups.peer.register":
            registered = params
            return ["registered": true, "target_install_id": "far"]
        case "groups.log":
            let since = params["since_seq"] as? Int ?? 0
            sinceSeqs.append(since)
            if since == 1, let logPause {
                self.logPause = nil
                logStarted?.yield(())
                for await _ in logPause { break }
            }
            if let override = logOverrides[since] { return override }
            guard since < latest else {
                return ["events": [], "cursor": latest, "latest_seq": latest, "has_more": false]
            }
            let seq = since + 1
            return [
                "events": [
                    ["seq": seq, "event_id": "e\(seq)", "kind": "message.user", "payload": ["text": "m\(seq)"]]
                ],
                "cursor": seq, "latest_seq": latest, "has_more": seq < latest,
            ]
        case "groups.state":
            stateRequests += 1
            if let statePause {
                stateStarted?.yield(())
                for await _ in statePause { break }
            }
            return stateOverride ?? [
                "driver_status": [
                    "working": true, "blocked": true,
                    "pending_actions": [
                        ["kind": "retry", "task_id": "t9", "member_id": "zephyr", "execution_generation": 3],
                        [
                            "kind": "approval", "member_id": "zephyr", "task_id": "t", "execution_generation": 1,
                            "request_id": "q", "approval": ["command": "rm -rf build"],
                        ],
                    ],
                ]
            ]
        default:
            return [:]
        }
    }
}

@MainActor
private func withTestClipboard(_ perform: (NSPasteboard) throws -> Void) rethrows {
    let clipboard = NSPasteboard.general
    let saved = (clipboard.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
            if let data = item.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
    }
    clipboard.clearContents()
    defer {
        clipboard.clearContents()
        if !saved.isEmpty { clipboard.writeObjects(saved) }
    }
    try perform(clipboard)
}

private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "GroupChatTests.\(UUID().uuidString)")!
}
