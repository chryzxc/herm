import Combine
import Foundation
import Testing

@testable import Herm

struct SessionWorktreeTests {
    @Test func parsesSecretFreeStructuredSummaries() throws {
        let data = Data(
            #"{"session_id":"session-1","export":{"format":"jsonl","record_count":3},"history":{"event_count":4,"latest_at":"2026-08-29T12:00:00Z"},"worktree":{"id":"tree-1","session_id":"session-1","state":"ready"}}"#
                .utf8)

        let projection = try #require(WorktreeService.parse(data: data, forSessionID: "session-1"))

        #expect(projection.state == .ready)
        #expect(projection.export?.recordCount == 3)
        #expect(projection.history?.eventCount == 4)
        #expect(projection.worktree?.sessionID == "session-1")
        #expect(projection.worktree?.path == nil)
    }

    @Test func rejectsHumanTablesTranscriptsPromptsAndPaths() {
        let table = Data("SESSION ID  MESSAGES\nsession-1  4".utf8)
        #expect(WorktreeService.parse(data: table, forSessionID: "session-1") == nil)

        let unsafe = Data(
            #"{"session_id":"session-1","export":{"format":"md","prompt":"secret prompt","transcript":"raw transcript","path":"/Users/me/project"}}"#
                .utf8)
        #expect(WorktreeService.parse(data: unsafe, forSessionID: "session-1") == nil)
    }

    @Test func reportsMalformedUnsupportedUnavailableAndStaleStates() throws {
        let malformed = Data(#"{"session_id":"session-1","export":{"format":"yaml","record_count":1}}"#.utf8)
        #expect(WorktreeService.parse(data: malformed, forSessionID: "session-1")?.state == .malformed)

        let unsupported = Data(#"{"session_id":"session-1","export":{"format":"trace","record_count":1}}"#.utf8)
        #expect(WorktreeService.parse(data: unsupported, forSessionID: "session-1")?.state == .unsupported)

        let unavailable = Data(#"{"session_id":"session-1","status":"unavailable"}"#.utf8)
        #expect(WorktreeService.parse(data: unavailable, forSessionID: "session-1")?.state == .unavailable)

        let stale = Data(
            #"{"session_id":"session-1","status":"stale","export":{"format":"jsonl","record_count":1}}"#.utf8)
        #expect(WorktreeService.parse(data: stale, forSessionID: "session-1")?.state == .stale)
    }

    @Test func worktreeContextCannotTransferBetweenSessionIDs() throws {
        let data = Data(
            #"{"session_id":"session-1","worktree":{"id":"tree-1","session_id":"session-1","state":"ready"}}"#.utf8)

        #expect(WorktreeService.parse(data: data, forSessionID: "session-2")?.state == .malformed)
        #expect(WorktreeService.parse(data: data, forSessionID: "session-2")?.worktree == nil)
    }

    @Test func availabilityProjectionIsReadOnlyAndExplicit() {
        let projection = SessionWorkspaceAvailability(
            sessionID: "session-1", export: .ready, history: .unsupported, worktree: .unavailable)
        #expect(projection.sessionID == "session-1")
        #expect(projection.export == .ready)
        #expect(projection.history == .unsupported)
        #expect(projection.worktree == .unavailable)
    }
}

extension SessionWorktreeTests {
    @Test func badgeRefreshSeparatesInvalidationFromForcedRead() {
        let initial = WorktreeBadgeRevision(fresh: false)
        let automatic = WorktreeBadgeRevision(fresh: false)
        let explicit = WorktreeBadgeRevision(fresh: true)
        #expect(initial.id != automatic.id)
        #expect(!automatic.fresh)
        #expect(explicit.fresh)
    }

    @Test func worktreeBadgeDistinguishesPendingAndUnavailable() {
        #expect(RepositoryService.worktreeStatus(snapshot: nil, isPrunable: false) == "")
        #expect(RepositoryService.worktreeStatus(snapshot: nil, isPrunable: true) == "Unavailable")
    }

    @Test func repositoryReadFlightsDoNotCacheCompletedReads() async {
        let flights = RepositoryReadFlights<String, Int>()
        let counter = RepositoryFlightTestCounter()
        let first = await flights.read(key: "checkout") { await counter.next() }
        let second = await flights.read(key: "checkout") { await counter.next() }
        #expect(first == 1)
        #expect(second == 2)
    }

    @Test func worktreeDiscoveryDoesNotCacheCompletedProbes() async {
        let counter = RepositoryFlightTestCounter()
        let path = "/worktree-\(UUID())"
        let runner: RepositoryWorktreeDiscovery.Runner = { _, _ in
            let count = await counter.next()
            return ("/common-\(count)", 0)
        }
        let first = await RepositoryWorktreeDiscovery.commonDirectory(path: path, fresh: false, runner: runner)
        let second = await RepositoryWorktreeDiscovery.commonDirectory(path: path, fresh: false, runner: runner)
        #expect(first == "/common-1")
        #expect(second == "/common-2")
    }

    @Test func overlappingRegistrationsSharePendingListing() async {
        let gate = RegistrationTestGate()
        let base = "/registration-\(UUID())"
        let runner: RepositoryWorktreeDiscovery.Runner = { path, args in await gate.run(path: path, arguments: args) }
        let first = Task { await RepositoryService.worktreeRegistration(path: base, runner: runner) }
        await gate.waitForListing()
        let same = Task { await RepositoryService.worktreeRegistration(path: base, runner: runner) }
        let linked = Task { await RepositoryService.worktreeRegistration(path: base + "-linked", runner: runner) }
        await gate.waitForLinkedProbe()
        await gate.release()
        let results = await (first.value, same.value, linked.value)
        #expect(results.0.listing?.count == 1 && results.1.listing?.count == 1 && results.2.listing?.count == 1)
        let counts = await gate.counts()
        #expect(counts.probes == 2)
        #expect(counts.listings == 1)
    }

    @MainActor
    @Test func popoutRejectsOldCompletionAndKeepsRetryForListingFailure() async {
        let gate = PopoutTestGate()
        let model = DockModel(initialSessionID: "popout-test", loadArchives: false)
        let control = ControlCenterModel()
        let state = ConversationWorktreeState { path, fresh in await gate.read(path: path, fresh: fresh) }
        defer {
            state.stop()
            model.shutdown()
        }
        let (unavailable, unavailableSignal) = AsyncStream<Bool>.makeStream()
        let unavailableLink = state.$worktreesUnavailable.dropFirst().sink { unavailableSignal.yield($0) }
        let (rows, rowsSignal) = AsyncStream<[RepositoryWorktreeSummary]?>.makeStream()
        let rowsLink = state.$worktrees.dropFirst().sink { rowsSignal.yield($0) }
        defer {
            unavailableLink.cancel()
            unavailableSignal.finish()
            rowsLink.cancel()
            rowsSignal.finish()
        }
        var unavailableEvents = unavailable.makeAsyncIterator()
        var rowEvents = rows.makeAsyncIterator()
        model.sessionWorkspace = HermesSessionWorkspace(cwd: "/old", repositoryPath: "/old")
        state.track(model, control: control)
        await gate.waitForOldRead()
        model.sessionWorkspace = HermesSessionWorkspace(cwd: "/new", repositoryPath: "/new")
        await gate.releaseOldRead()
        while await unavailableEvents.next() != true {}
        #expect(state.repositoryPath == "/new")
        #expect(state.worktreesUnavailable)
        let picker = state.picker(for: model, openInMain: { _ in })
        #expect(picker != nil)
        picker?.onOpen?()
        var delivered: [RepositoryWorktreeSummary]?
        while delivered == nil { delivered = await rowEvents.next() ?? nil }
        #expect(delivered?.map(\.path) == ["/fresh"])
        #expect(await gate.sawFreshRead())
    }

    @MainActor
    @Test func confirmedCheckoutKeepsRetryAfterProbeFailure() async throws {
        let model = DockModel(initialSessionID: "retry-test", loadArchives: false)
        let control = ControlCenterModel()
        let state = ConversationWorktreeState { _, fresh in fresh ? (false, nil) : (true, []) }
        defer {
            state.stop()
            model.shutdown()
        }
        let (events, signal) = AsyncStream<Bool>.makeStream()
        let link = state.$worktreesUnavailable.dropFirst().sink { signal.yield($0) }
        let (rows, rowsSignal) = AsyncStream<[RepositoryWorktreeSummary]?>.makeStream()
        let rowsLink = state.$worktrees.dropFirst().sink { rowsSignal.yield($0) }
        defer {
            link.cancel()
            signal.finish()
            rowsLink.cancel()
            rowsSignal.finish()
        }
        var rowEvents = rows.makeAsyncIterator()
        var unavailableEvents = events.makeAsyncIterator()
        model.sessionWorkspace = HermesSessionWorkspace(cwd: "/checkout", repositoryPath: "/checkout")
        state.track(model, control: control)
        while let event = await rowEvents.next(), event == nil {}
        let picker = try #require(state.picker(for: model, openInMain: { _ in }))
        picker.onOpen?()
        while let unavailable = await unavailableEvents.next(), !unavailable {}
        #expect(state.worktreesUnavailable)
        #expect(state.picker(for: model, openInMain: { _ in }) != nil)
    }

    @Test func findsExternalWorktreeAndItsOwnRoot() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("herm-trees-\(UUID())")
        let repo = base.appendingPathComponent("source")
        let tree = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path] + arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        try git(["init", "--quiet"])
        try "hello".write(to: repo.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        try git(["add", "file.txt"])
        try git([
            "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--quiet", "-m", "initial",
        ])
        try git(["worktree", "add", "--quiet", "-b", "feature/example", tree.path])
        let nonGit = await RepositoryService.worktreeRegistration(path: base.path)
        #expect(!nonGit.isGit && nonGit.listing == nil)
        let registered = await RepositoryService.worktreeRegistration(path: repo.path)
        #expect(registered.isGit && registered.listing != nil)
        let trees = try #require(await RepositoryService.worktrees(path: repo.path))
        #expect(trees.allSatisfy { $0.snapshot == nil })
        let detail = await RepositoryService.worktreeDetail(path: tree.path)
        #expect(detail.isGitRepository)
        let expected = tree.resolvingSymlinksInPath().path
        #expect(
            trees.contains {
                URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == expected
                    && $0.branch == "feature/example"
            })
        let root = await RepositoryService.worktreeRoot(path: tree.path)
        #expect(root.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == expected)
        #expect(await RepositoryService.worktrees(path: base.appendingPathComponent("missing").path) == nil)
    }
}

private actor RepositoryFlightTestCounter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

private actor RegistrationTestGate {
    private var probes = 0
    private var listings = 0
    private var linkedStarted = false
    private var released = false
    private var listingWaiter: CheckedContinuation<Void, Never>?
    private var linkedWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func run(path: String, arguments: [String]) async -> (output: String, exitCode: Int32) {
        if arguments.first == "rev-parse" {
            probes += 1
            if path.hasSuffix("-linked") {
                linkedStarted = true
                linkedWaiter?.resume()
                linkedWaiter = nil
            }
            return ("/common-registration-fixture", 0)
        }
        listings += 1
        listingWaiter?.resume()
        listingWaiter = nil
        if !released { await withCheckedContinuation { releaseWaiters.append($0) } }
        return ("worktree /fixture\0HEAD abcdef123456\0branch refs/heads/main\0", 0)
    }

    func waitForListing() async {
        if listings == 0 { await withCheckedContinuation { listingWaiter = $0 } }
    }
    func waitForLinkedProbe() async {
        if !linkedStarted { await withCheckedContinuation { linkedWaiter = $0 } }
    }
    func release() {
        released = true
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }
    func counts() -> (probes: Int, listings: Int) { (probes, listings) }
}

private actor PopoutTestGate {
    private var started = false
    private var freshRead = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func read(path: String, fresh: Bool) async -> (isGit: Bool, listing: [RepositoryWorktreeSummary]?) {
        if path == "/old" {
            started = true
            startedWaiter?.resume()
            startedWaiter = nil
            await withCheckedContinuation { releaseWaiter = $0 }
            return (true, [])
        }
        freshRead = freshRead || fresh
        if fresh {
            return (
                true,
                [
                    RepositoryWorktreeSummary(
                        path: "/fresh", displayName: "fresh", branch: nil, headRevision: nil,
                        isDetached: false, isLocked: false, isPrunable: false, snapshot: nil)
                ]
            )
        }
        return (true, nil)
    }
    func waitForOldRead() async {
        if !started { await withCheckedContinuation { startedWaiter = $0 } }
    }
    func releaseOldRead() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
    func sawFreshRead() -> Bool { freshRead }
}
