import SwiftUI
import Testing

@testable import Herm

struct SessionWorkerFileMapTests {
    private typealias Map = SessionWorkerFileMap

    @Test func sharedPathsLeadAndEachWorkerCountsOnce() throws {
        let map = try Map([
            .init(
                id: "a", goal: "Layout", status: "complete", filesRead: ["Cache/Row.swift", "UI/Row.swift"],
                filesWritten: ["UI/View.swift", "UI/Row.swift", "UI/Row.swift"]),
            .init(id: "b", goal: "Sync", status: "running", filesWritten: ["UI/Row.swift"]),
            .init(id: "c", goal: "Verify", status: "complete", filesRead: ["UI/Row.swift", "UI/Row.swift"]),
        ])
        #expect(map.pages.first?.paths.first == "UI/Row.swift")
        #expect(map.writers["UI/Row.swift"] == 2)
        #expect(map.links[.file("UI/Row.swift")]?.count == 3)
        #expect(map.links[.worker("a")]?.count == 3)
        #expect(map.access[.init(worker: "a", path: "UI/Row.swift")] == .both)
        #expect(map.access[.init(worker: "a", path: "Cache/Row.swift")] == .read)
        #expect(map.access[.init(worker: "b", path: "UI/Row.swift")] == .wrote)
        #expect(map.links[.file("Row.swift")] == nil)
    }

    @Test func unrelatedJournalUpdatesReuseTheIndex() throws {
        var worker = HermesSubagent(id: "reader", goal: "Check", status: "running", filesRead: ["A"])
        let map = try Map([worker])
        worker.toolCount += 1
        worker.latestActivity = "Checking"
        worker.status = "complete"
        #expect(map.matches([worker]))
        #expect(!map.matches([]))
        worker.filesWritten = ["A"]
        #expect(!map.matches([worker]))
        worker.filesWritten = []
        worker.name = "Test worker"
        #expect(!map.matches([worker]))
    }

    @Test func missingEvidenceMakesNoConnections() throws {
        let empty = try Map([
            .init(id: "idle", goal: "", status: "running"),
            .init(id: "reader", goal: "", status: "done", filesRead: [""]),
            .init(id: "", goal: "", status: "done", filesWritten: ["A"]),
        ])
        #expect(empty.pages.isEmpty)
        #expect(empty.access.isEmpty)
        #expect(!empty.truncated)
    }

    @Test func densePagesBoundTheRenderedWorkAndKeepEveryLinkReachable() throws {
        let paths = (0..<100).map { "Fixtures/\($0).swift" }
        let reports = (0..<100).map { HermesSubagent(id: "w\($0)", goal: "", status: "done", filesRead: paths) }
        let map = try Map(reports)
        #expect(!map.truncated)
        #expect(map.pages.count == 625)
        #expect(map.access.count == 10_000)
        #expect(map.pages.allSatisfy { $0.workers.count == 4 && $0.paths.count == 4 && $0.links.count == 16 })
        let links = map.pages.flatMap(\.links)
        #expect(links.count == 10_000)
        #expect(Set(links) == Set(map.access.keys))
        let last = try #require(links.last)
        #expect(map.pageIndex(for: last, preferredWorker: "w1") == map.pages.count - 1)
        let preferred = map.pageIndex(for: .init(worker: "old", path: "gone"), preferredWorker: "w99")
        #expect(map.pages[preferred].workers.contains("w99"))
    }

    @Test func sparsePagesOnlyShowConnectedNodes() throws {
        let reports = (0..<33).map {
            HermesSubagent(id: "w\($0)", goal: "", status: "done", filesRead: ["Common", "Private/\($0)"])
        }
        let map = try Map(reports)
        for page in map.pages {
            #expect(Set(page.workers) == Set(page.links.map(\.worker)))
            #expect(Set(page.paths) == Set(page.links.map(\.path)))
            #expect(!page.paths.isEmpty && !page.workers.isEmpty)
        }
    }

    @Test func excessiveReportsAreExplicitlyPartial() throws {
        let paths = Array(repeating: "file", count: Map.reportLimit)
        let worker = HermesSubagent(id: "w", goal: "", status: "done", filesRead: paths)
        #expect(try !Map([worker]).truncated)
        let later = HermesSubagent(id: "later", goal: "", status: "done", filesRead: ["extra"])
        let map = try Map([worker, later])
        #expect(map.truncated)
        #expect(map.matches([worker, later]))
        #expect(!map.matches([worker]))
        #expect(!map.matches([later, worker]))
        #expect(map.pages.count == 1)
        #expect(map.pages[0].links.count == 1)
    }

    @Test func supersededWorkStops() async throws {
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Map([HermesSubagent(id: "w", goal: "", status: "done", filesRead: ["R"])])
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    @MainActor @Test func renderFileMap() async throws {
        guard let output = ProcessInfo.processInfo.environment["HERM_FILE_MAP_PREVIEW_DIR"] else { return }
        let reports = [
            HermesSubagent(
                id: "layout", name: "Layout", goal: "", status: "done",
                filesWritten: ["TrailList.swift", "MapRow.swift"]),
            HermesSubagent(
                id: "sync", name: "Sync", goal: "", status: "running",
                filesWritten: ["Sync.swift", "MapRow.swift"]),
            HermesSubagent(
                id: "checks", name: "QA", goal: "", status: "done",
                filesRead: ["MapRow.swift", "Sync.swift"], filesWritten: ["SyncTests.swift"]),
        ]
        for width in [300, 340, 680] {
            let view = SessionWorkerFileView(
                reports: reports, revision: 1, preferredWorker: nil, botMode: nil, open: { _ in }
            ).frame(width: CGFloat(width), height: 550).background(Color.dockCanvas).dockThemedRoot()
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 550)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appendingPathComponent("map-\(width).png"))
        }
    }
}
