import Foundation
import Testing

@testable import Herm

struct ConnectedReviewTests {
    @Test func impactFollowsOnlyUniqueRelativeImports() {
        let index = RepositorySourceIndex(path: "src/ui/a.ts", source: "import { read } from '../reader'")
        let files: Set<String> = ["src/ui/a.ts", "src/reader.ts"]
        #expect(
            RepositorySourceIndex.dependents(of: "src/reader.ts", in: [index.path: index], inventory: files) == [
                index.path
            ])
        #expect(
            RepositorySourceIndex.dependents(
                of: "src/reader.ts", in: [index.path: index], inventory: files.union(["src/reader.js"])
            ).isEmpty)
    }

    @MainActor @Test func turnNeedsCleanAcknowledgedNonoverlappingStartAndReply() {
        let origin = QuickDestination(profileID: nil, sessionID: "example")
        var baseline = TurnRepositoryBaseline(
            origin: origin, path: "/example", head: "abc", clean: true, capturedAt: .now)
        #expect(!baseline.hasVerifiedStart)
        baseline.acknowledged = true
        baseline.started = true
        baseline.completed = true
        #expect(!baseline.hasVerifiedStart)
        baseline.completionRowID = 10
        #expect(baseline.hasVerifiedStart)
        baseline.concurrent = true
        #expect(!baseline.hasVerifiedStart)
    }

    @Test func checkReferenceDoesNotTransferSignedQuery() {
        let check = GitHubCheckSummary(
            id: "a", name: "Build", status: "completed", conclusion: "failure",
            detailsURL: URL(string: "https://example.org/jobs/1?private=value#section"))
        #expect(check.investigationReference == "Build https://example.org/jobs/1")
    }

    @Test func headingsUseOccurrenceAndIgnoreCode() {
        let sections = ReportSection.split("# Result\n```\n# Not a heading\n```\n# Result")
        #expect(sections.map(\.id) == [0, 1])
        #expect(sections.compactMap(\.title) == ["Result", "Result"])
        #expect(ReportSection.split("Title\n=====\n\nAgain\n-----").compactMap(\.title) == ["Title", "Again"])
    }

    @Test func ordersDeclaredPrerequisitesButNotCyclesOrMissingNodes() {
        #expect(ReviewRelationships.dependencies("Depends on: #1, #3\nSee #7\n```\nDepends on #9\n```") == [1, 3])
        let result = ReviewRelationships.order([1: [2], 2: [], 3: [4], 4: [3], 5: [7]])
        #expect(result.ordered == [2, 1])
        #expect(result.blocked == [3, 4, 5])
        let edges = WorkflowEdge.parse("jobs:\n  deploy:\n    needs: [check, test]", source: "ci.yml")
        #expect(edges.map(\.needs) == ["check", "test"])
    }

    @Test func junitKeepsAssertionNotLogAndRejectsEntities() throws {
        let report =
            "<testsuite name='A'><testcase name='b'><failure>Expected two</failure><system-out>log</system-out></testcase></testsuite>"
        let rows = try #require(ReviewTestReport.read(Data(report.utf8)))
        #expect(rows.first?.assertion == "failure\nExpected two")
        #expect(ReviewTestReport.read(Data(("<!DOCTYPE testsuite>" + report).utf8)) == nil)
    }

    @Test func areaIsProportionalAndBinaryRowsAreSeparate() {
        let input = [
            ChangeVolume(id: "a", added: 3, removed: 0, binary: false),
            ChangeVolume(id: "b", added: 0, removed: 1, binary: false),
            ChangeVolume(id: "c", added: 0, removed: 0, binary: true),
        ]
        let tiles = ChangeVolume.layout(input, in: CGRect(x: 0, y: 0, width: 100, height: 50))
        #expect(tiles.map(\.file.id) == ["a", "b"])
        #expect(tiles.first?.rect.width == 75)
    }

    @Test func twoWorkersAndManualEditDoNotImplyLineOwnership() {
        let reports = [
            ReportedFileActivity(worker: "A", paths: ["a.swift"]),
            ReportedFileActivity(worker: "B", paths: ["/repo/a.swift"]),
            ReportedFileActivity(worker: "C", paths: ["other/a.swift"]),
        ]
        let mixed = DiffDocument(path: "a.swift", patch: "@@ -1 +1,3 @@\n+A\n+B\n+manual")
        #expect(ReportedFileActivity.contributors(to: mixed.path, root: "/repo", reports: reports) == ["A", "B"])
        #expect(ReportedFileActivity.contributors(to: "manual.swift", root: "/repo", reports: reports).isEmpty)
        #expect(mixed.lines.last?.text == "+manual")
    }

    @MainActor @Test func onlySelectedOpenNotesLeaveTheChecklist() throws {
        let doc = DiffDocument(path: "a", patch: "@@ -1 +1 @@\n-old\n+new")
        let selection = DiffSelection(lines: Array(doc.lines.suffix(1)))
        let store = RevisionNoteStore()
        let open = RevisionNote(documentID: doc.identity, path: "a", selection: selection, text: "include")
        let resolved = RevisionNote(
            documentID: doc.identity, path: "a", selection: selection, text: "exclude", disposition: .resolved)
        store.notes = [open, resolved]
        #expect(store.prompt.isEmpty)
        store.selected = [open.id, resolved.id]
        #expect(store.prompt.contains("include"))
        #expect(!store.prompt.contains("exclude"))
        #expect(store.notes.count == 2)
    }

    @Test func movedAnchorRequiresUniqueSurroundings() {
        let patch = "@@ -1,2 +1,3 @@\n before\n+new\n after"
        let lines = DiffDocument(path: "a", patch: patch).lines
        let selection = DiffSelection(lines: lines.filter { $0.kind == .addition })
        let anchor = RevisionAnchor(selection: selection, lines: lines)
        let moved = DiffDocument(path: "a", patch: patch.replacingOccurrences(of: "+1,3", with: "+8,3"))
        #expect(anchor.unique(selection, in: moved.lines)?.first?.newLine == 9)
        #expect(anchor.unique(selection, in: moved.lines + lines) == nil)
    }
}
