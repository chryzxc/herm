import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

struct RichResultPreviewTests {
    private let session = HermesSession(
        id: "result", profileID: "research", title: "Research", preview: "",
        startedAt: nil, messageCount: 0, source: "herm")

    private func prepare(_ response: [String: Any]) async throws -> EdgeResultContent? {
        try await EdgeResultContent.prepare(UncheckedTranscriptValue(value: response), session: session)
    }

    private func reply(_ surface: RichSurface) throws -> String {
        let json = String(decoding: try JSONEncoder().encode(surface), as: UTF8.self)
        return "Report\n```herm-ui\n\(json)\n```\nEnd of report"
    }

    private func legacy(_ block: RichBlock) -> RichSurface {
        RichSurface(
            version: 1, id: "results", title: "Trail visits", fallback: "Peak attendance on Tuesday.",
            kind: .native, blocks: [block])
    }

    private func visits(count: Int = 7) -> RichSurface {
        let dataset = RichDataset(
            id: "trails",
            columns: [
                .init(id: "day", title: "Day", type: .text),
                .init(id: "north", title: "North", type: .number, unit: "visits"),
                .init(id: "south", title: "South", type: .number),
            ],
            rows: (1...count).map { day in
                .init(id: "day-\(day)", values: ["Day \(day)", "\(day * 5)", "\(day * 2)"])
            })
        return RichSurface(
            version: 2, id: "visits", title: "Trail visits", fallback: "Attendance by trail.",
            kind: .native,
            blocks: [
                RichBlock(type: .table, id: "rows", payload: .table(.init(dataset: "trails"))),
                RichBlock(
                    type: .chart, id: "plot",
                    payload: .chart(
                        .init(dataset: "trails", label: "day", series: ["north", "south"], style: "bar"))),
            ], datasets: [dataset], metadata: .init(source: "Trail survey", fictional: true))
    }

    @Test func savedReplyKeepsCopyTextProvenanceAndFilesWithoutInteractiveArtifacts() async throws {
        let source = try reply(visits())
        let saved = try await prepare(
            [
                "profile": "research", "session_id": "result",
                "data": [
                    ["role": "user", "content": "Summarize visits"],
                    ["role": "tool", "tool_name": "generate_pdf", "content": #"{"output_path":"/tmp/report.pdf"}"#],
                    ["role": "assistant", "row_id": 27, "content": source],
                ],
            ])
        let result = try #require(saved)
        let visual = try #require(result.preview)
        #expect(result.text == GenerativeUIIntegration.plainText(source))
        #expect(result.revisionID == "27")
        #expect(result.artifacts.map(\.value) == ["/tmp/report.pdf"])
        #expect(result.text.contains("Day 7 | 35 | 14"))
        #expect(!result.text.contains("herm-ui"))
        #expect(visual.title == "Trail visits")
        #expect(!visual.caption.contains("Trail visits"))
        #expect(!visual.caption.contains("Day 7"))
        #expect(!visual.caption.contains("Dataset:"))
        #expect(visual.caption.hasPrefix("Report"))
        #expect(visual.caption.hasSuffix("End of report"))
        #expect(visual.caption.contains("Trail survey"))
        #expect(visual.caption.contains("Fictional data"))
        #expect(visual.detail(at: 6) == "Day 7 · North 35 visits · South 14")
        #expect(visual.detail(at: 7).isEmpty)
        #expect(visual.destination(from: 6, paging: true, forward: false) == 0)
        #expect(visual.destination(from: 5, paging: true, forward: true) == 6)
        #expect(visual.destination(from: 6, paging: true, forward: true) == nil)
        #expect(visual.destination(from: 6, paging: false, forward: false) == 5)
        #expect(visual.destination(from: 0, paging: false, forward: false) == nil)
    }

    @Test func onlyTheLastAnswerOnAnExplicitReadMaySupplyAVisual() async throws {
        let source = try reply(visits())
        let saved = try await prepare(
            [
                "data": [
                    ["role": "assistant", "row_id": 9, "content": source],
                    ["role": "user", "content": source],
                    ["role": "assistant", "row_id": 11, "content": source, "tool_calls": [["id": "tool"]]],
                    ["role": "assistant", "row_id": 12, "content": source, "display_content": "Plain answer"],
                    ["role": "assistant", "row_id": 13, "content": source, "tool_calls": #"[{"id":"tool"}]"#],
                    ["role": "assistant", "row_id": 14, "content": source, "display_kind": "hidden"],
                ]
            ])
        #expect(saved?.text == "Plain answer")
        #expect(saved?.revisionID == "12")
        #expect(saved?.preview == nil)
        #expect(saved?.artifacts.isEmpty == true)
        let routine = try EdgeResultContent.parse(
            ["data": [["role": "assistant", "content": source]]], session: session)
        #expect(routine?.preview == nil)
        #expect(routine?.text.contains("Day 7") == true)
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await prepare(["session_id": "other", "data": [["role": "assistant", "content": source]]])
        }
    }

    @Test func ordinaryReadsKeepFileContextAndReferencesFromTheirOwnTurn() async throws {
        let text = "Report [source](https://example.org/report)\nMEDIA:/tmp/output.csv"
        let turn: [[String: Any]] = [
            ["role": "user", "content": "Write a report"],
            ["role": "tool", "tool_name": "generate_pdf", "context": #"{"output_path":"/tmp/summary.pdf"}"#],
            ["role": "assistant", "id": 8, "text": text],
        ]
        let expected = Set(ArtifactService.extract(session: session, messages: turn).map(\.value))
        #expect(expected == ["/tmp/output.csv", "/tmp/summary.pdf", "https://example.org/report"])
        let saved = try await prepare(["data": [["role": "assistant", "content": "MEDIA:/tmp/old.pdf"]] + turn])
        let result = try #require(saved)
        #expect(result.text == text)
        #expect(result.preview == nil)
        #expect(Set(result.artifacts.map(\.value)) == expected)
        #expect(result.revisionID == "8")
    }

    @Test func legacyChartAndTableUseSourceOrderAndExactValues() throws {
        let chart = legacy(
            .init(
                type: .chart, style: "line", points: [.init(label: "Tue", value: 4.5), .init(label: "Wed", value: 2)]))
        let visual = try #require(RichResultPreview.make(RichDocument(try reply(chart))))
        #expect(visual.chart?.style == "line")
        #expect(visual.detail(at: 0) == "Tue · Value 4.5")
        let table = legacy(.init(type: .table, columns: ["Day", "Visits"], rows: [["Tue", "4.50"], ["Wed", "2"]]))
        let grid = try #require(RichResultPreview.make(RichDocument(try reply(table))))
        #expect(grid.chart == nil)
        #expect(grid.dataset.rows.first?.values == ["Tue", "4.50"])
        #expect(!grid.caption.contains("4.50"))
    }

    @Test func denseOrAmbiguousChartsFallBackToPagedRows() throws {
        let dense = try #require(RichResultPreview.make(RichDocument(try reply(visits(count: 33)))))
        #expect(dense.chart == nil)
        #expect(dense.dataset.rows.count == 33)
        let repeated = legacy(
            .init(type: .chart, style: "bar", points: [.init(label: "Tue", value: 1), .init(label: "Tue", value: 2)]))
        let grid = try #require(RichResultPreview.make(RichDocument(try reply(repeated))))
        #expect(grid.chart == nil)
        #expect(grid.dataset.rows.count == 2)
        let crowded = RichDatasetChartView.axisLabels((1...48).map(String.init), thinned: true, compact: true)
        #expect(crowded.count <= 5)
    }

    @Test func largeResultsStayBoundedAndNeverPagePastTheLastRow() async throws {
        let rows = (1...1_000).map { ["Day \($0)", String($0)] }
        let table = legacy(.init(type: .table, columns: ["Day", "Visits"], rows: rows))
        let source = try reply(table)
        let result = try await prepare(
            ["data": [["role": "assistant", "content": [["type": "text", "text": source]]]]])
        let grid = try #require(result?.preview)
        #expect(grid.dataset.rows.count == 1_000)
        #expect(result?.text.count == 12_000)
        #expect(grid.caption.count < 100)
        #expect(grid.destination(from: 990, paging: true, forward: true) == 996)
        #expect(grid.destination(from: 996, paging: true, forward: true) == nil)
        #expect(RichVoicePreview.rows(on: 166, total: 1_000) == 996..<1_000)
        let oversized = source + String(repeating: "x", count: RichResultPreview.byteLimit)
        let bounded = try await prepare(["data": [["role": "assistant", "row_id": 43, "content": oversized]]])
        #expect(bounded?.preview == nil)
        #expect(bounded?.text.count == 12_000)
        #expect(bounded?.artifacts.isEmpty == true)
    }

    @MainActor @Test func chartsAndLongTablesFitTheNarrowPeekInEachTheme() async throws {
        let previous = DockThemeRuntime.current
        let revision = DockThemeRuntime.revision
        defer {
            DockThemeRuntime.current = previous
            DockThemeRuntime.revision = revision
        }
        let rows = (1...1_000).map { ["Day \($0)", String($0)] }
        let table = legacy(.init(type: .table, columns: ["Day", "Visits"], rows: rows))
        let chart = try #require(RichResultPreview.make(RichDocument(try reply(visits()))))
        let grid = try #require(RichResultPreview.make(RichDocument(try reply(table))))
        for theme in [DockThemeID.warmLight, .slate, .glass, .mono] {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            for preview in [chart, grid] {
                let view = RichResultPreviewView(preview: preview)
                    .frame(width: 280).background(Color.dockCanvas).dockThemedRoot()
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: 280, height: 400)
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize.width <= 281)
                #expect((100...400).contains(host.fittingSize.height))
            }
            if let directory = ProcessInfo.processInfo.environment["NOTCH_SNAPSHOT_DIR"] {
                try await renderPeek(in: directory, theme: theme)
            }
        }
    }

    @MainActor private func renderPeek(in directory: String, theme: DockThemeID) async throws {
        let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let visits = [117, 162, 138, 196, 174, 245, 318]
        let dataset = RichDataset(
            id: "trails",
            columns: [
                .init(id: "day", title: "Day", type: .text),
                .init(id: "count", title: "Visits", type: .number),
            ],
            rows: days.indices.map { .init(id: days[$0], values: [days[$0], String(visits[$0])]) })
        let task = EdgeNotchTask(
            id: session.id, title: session.displayTitle, phase: .finished, statusLabel: "Finished",
            detail: nil, updatedAt: nil, isCurrent: false, isStatusCurrent: true, session: session)
        let chart = RichDatasetChart(dataset: dataset.id, label: "day", series: ["count"], style: "bar")
        for mode in ["chart", "table"] {
            let preview = RichResultPreview(
                title: "Trail visits", caption: "Sunday was the busiest day with 318 visits.",
                dataset: dataset, chart: mode == "chart" ? chart : nil)
            let view = EdgeResultPeek(
                target: EdgeResultTarget(task: task, session: session),
                load: { _ in EdgeResultContent(text: preview.caption, artifacts: [], preview: preview) },
                back: {}, reply: {}, openSession: {}, showingComparison: .constant(false)
            )
            .frame(width: 352, height: 336)
            .background(Color.dockCanvas).dockThemedRoot()
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 352, height: 336)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: theme == .warmLight ? .aqua : .darkAqua)
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
            }
            let bitmap = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 704, pixelsHigh: 672, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("result-\(theme.rawValue)-\(mode).png"))
        }
    }

    @Test func unsupportedOrInvalidSurfacesShowOnlyTheReadableExcerpt() throws {
        let html = RichSurface(
            version: 1, id: "page", title: "Report", fallback: "See the chat.", kind: .html,
            html: "<script>window.print()</script>")
        for source in [
            try reply(html), "```herm-ui\n{broken}\n```", "```herm-ui\n{broken}",
            try reply(legacy(.init(type: .table, columns: ["Day", "Visits"], rows: [["Tue"]]))),
            try reply(legacy(.init(type: .table, columns: ["Day"], rows: [[String(repeating: "x", count: 513)]]))),
            try reply(legacy(.init(type: .form, fields: [.init(id: "day", label: "Day", type: .text)]))),
        ] {
            let result = try #require(
                try EdgeResultContent.parse(
                    ["data": [["role": "assistant", "row_id": 55, "content": source]]],
                    session: session, includePreview: true))
            #expect(result.preview == nil)
            #expect(result.artifacts.isEmpty)
            #expect(!result.text.contains("<script>"))
            #expect(!result.text.contains("{broken}"))
            #expect(!result.text.contains("herm-ui"))
        }
    }
}
