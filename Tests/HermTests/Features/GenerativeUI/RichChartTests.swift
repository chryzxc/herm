import AppKit
import SwiftUI
import Testing

@testable import Herm

struct RichChartTests {
    @Test func densePlotsKeepTheViewportAndNeighboursButNotTheWholeHistory() {
        let start = RichDatasetChartView.visibleRows(count: 1_000, offset: 0, width: 720)
        let middle = RichDatasetChartView.visibleRows(count: 1_000, offset: 36_000, width: 720)
        let end = RichDatasetChartView.visibleRows(count: 1_000, offset: 71_320, width: 720)
        #expect(start.lowerBound == 0 && start.contains(10))
        #expect(middle.contains(499) && middle.contains(511) && middle.count < 60)
        #expect(end.upperBound == 1_000 && end.contains(989))
        #expect(RichDatasetChartView.visibleRows(count: 5, offset: -50, width: 400) == 0..<5)
    }

    @Test func breakdownStylesRequireMeaningfulScales() throws {
        func valid(_ style: String, _ values: [Double], target: Double? = nil) throws -> Bool {
            var payload: [String: Any] = [
                "style": style,
                "items": values.enumerated().map {
                    ["id": String($0.offset), "label": "Stage", "value": $0.element] as [String: Any]
                },
            ]
            payload["target"] = target
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(RichBreakdown.self, from: data).validate()
        }
        #expect(try !valid("boxplot", [1, 3, 2, 4, 5]))
        #expect(try !valid("radar", [1, 2, 3], target: 2))
        #expect(try !valid("waffle", [0, 0]))
        #expect(try valid("waterfall", [8, -5]))
        #expect(try !valid("waterfall", [Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude]))
        #expect(try valid("funnel", [80, 20, 0]))
        #expect(try !valid("funnel", [20, 30]))
        #expect(try !valid("composition", [0, 0]))
        #expect(try valid("composition", [0, 2, 4]))
        #expect(try !valid("goals", [1], target: 0))
        #expect(try valid("goals", [12], target: 10))
        #expect(try !valid("bars", [1], target: 10))
    }

    @Test func fallbackSelectsOneRegisteredExample() throws {
        for (request, id) in [
            ("How has traffic changed over time?", "dataset.line"),
            ("Show the spending split", "dataset.donut"),
            ("Compare their price ranges", "dataset.range"),
            ("Where are the busiest hours?", "dataset.heatmap"),
            ("Show a bar chart of requests", "dataset.chart"),
            ("Bar chart of requests over time", "dataset.chart"),
            ("How did we split our time?", "dataset.donut"),
            ("Turn these into a FAQ", "faq"),
            ("What are our key metrics?", "metrics"),
            ("Plot these numbers", "dataset.chart"),
            ("Summarize the code review", "findings"),
            ("Area chart of usage over time", "dataset.area"),
            ("Use a dot plot", "dataset.point"),
            ("Show meeting overlap", "breakdown.overlap"),
            ("Show temperature outlook", "breakdown.weather"),
            ("Show risk matrix", "breakdown.risk"),
            ("Show test suite breakdown", "breakdown.tests"),
            ("Show sprint burndown", "breakdown.burndown"),
            ("Show dumbbell chart", "breakdown.dumbbell"),
            ("Show bill splitter", "breakdown.split"),
            ("Show recipe scaler", "breakdown.scale"),
            ("Show unit price comparison", "breakdown.unitPrice"),
            ("Show shopping basket", "breakdown.basket"),
            ("Show budget planner", "breakdown.budget"),
            ("Show time budget", "breakdown.focus"),
            ("Show leaderboard", "breakdown.standings"),
            ("Show statistical summary", "breakdown.summary"),
            ("Show habit tracker", "facts.habit"),
            ("Show option shortlist", "facts.shortlist"),
            ("Show priority sorter", "facts.order"),
            ("Show seating plan", "facts.seating"),
            ("Show spelling practice", "facts.spelling"),
            ("Show packing list by bag", "facts.packing"),
            ("Show service status", "facts.status"),
            ("Show scatter plot", "breakdown.scatter"),
            ("Show slope chart", "breakdown.slope"),
            ("Show grouped bars", "breakdown.paired"),
            ("Show stacked columns", "breakdown.stacked"),
            ("Show bullet chart", "breakdown.bullet"),
            ("Show population pyramid", "breakdown.pyramid"),
            ("Show gantt chart", "breakdown.gantt"),
            ("Show confidence band", "breakdown.band"),
            ("Show capacity rings", "breakdown.capacity"),
            ("Show itemized invoice", "breakdown.invoice"),
            ("Show histogram", "breakdown.histogram"),
            ("Show rank changes", "breakdown.ranks"),
            ("Show star ratings", "breakdown.stars"),
            ("Show poll results", "breakdown.votes"),
            ("Show world clocks", "breakdown.clock"),
            ("Show month calendar", "facts.month"),
            ("Show weekly schedule", "facts.week"),
            ("Show practice quiz", "facts.quiz"),
            ("Show matching game", "facts.match"),
            ("Show parallel translation", "facts.bilingual"),
            ("Show quote collection", "facts.quote"),
            ("Show dialogue transcript", "facts.chat"),
            ("Show pros and cons", "facts.pros"),
            ("Show swimlane diagram", "facts.swimlane"),
            ("Show org chart", "facts.org"),
            ("Show breadcrumb trail", "facts.breadcrumb"),
            ("Show release notes", "facts.release"),
            ("Show recipe ingredients", "facts.recipe"),
            ("Show contact directory", "facts.contacts"),
            ("Show tabbed guide", "facts.tabs"),
            ("Show waterfall chart", "breakdown.waterfall"),
            ("Show diverging bars", "breakdown.diverging"),
            ("Show lollipop chart", "breakdown.lollipop"),
            ("Show pareto chart", "breakdown.pareto"),
            ("Show waffle chart", "breakdown.waffle"),
            ("Show radial gauges", "breakdown.gauges"),
            ("Show radar chart", "breakdown.radar"),
            ("Show step chart", "breakdown.step"),
            ("Show running total", "breakdown.cumulative"),
            ("Show box plot", "breakdown.boxplot"),
            ("Show flashcards", "facts.flashcards"),
            ("Show searchable glossary", "facts.glossary"),
            ("Show meeting agenda", "facts.agenda"),
            ("Show route stops", "facts.route"),
            ("Show keyboard shortcuts", "facts.shortcuts"),
            ("Show color palette", "facts.palette"),
            ("Show kanban board", "facts.kanban"),
            ("Show priority matrix", "facts.quadrant"),
            ("Show wording changes", "facts.revisions"),
            ("Show guided walkthrough", "facts.walkthrough"),
            ("Show the conversion funnel", "breakdown.funnel"),
            ("Show progress toward our goals", "breakdown.goals"),
            ("Draw a composition bar", "breakdown.composition"),
            ("Give me a cost breakdown", "breakdown"),
            ("List release milestones", "timeline"),
            ("Draw a dependency graph", "graph"),
            ("Make a packing list", "checklist"),
            ("Summarize CI results", "workflow"),
            ("Compare our options", "comparison"),
        ] {
            let prompt = try #require(RichFeatureRegistry.writtenInstructions(for: request))
            let examples = prompt.split(separator: "\n").filter { $0.hasPrefix("{") }
            let feature = try #require(RichFeatureRegistry.local.first { $0.id == id })
            #expect(examples.map(String.init) == [RichFeatureRegistry.exampleSurface(feature)], "\(request)")
            #expect(RichFeatureRegistry.reference.contains(feature.example))
        }
        for request in ["Hello", "What is a heatmap?", "Implement a donut chart", "Fix the checklist view"] {
            #expect(RichFeatureRegistry.writtenInstructions(for: request)?.contains(#""blocks""#) == false)
        }
        for request in ["Compare these, JSON only", "No charts, show the trend", "Timeline as plain text"] {
            #expect(RichFeatureRegistry.writtenInstructions(for: request) == nil)
        }
    }

    @Test func comparisonBarsRequireVaryingNonnegativeMeasurements() throws {
        func scales(_ column: String, _ last: String = "5") throws -> [Int: Double] {
            try #require(RichMarkdownTable("Name | \(column)\n--- | ---\nA | 2\nB | 2\nC | \(last)")).comparisonScales
        }
        #expect(try scales("Size (KB)") == [1: 5])
        #expect(try scales("Latency", "1.25") == [1: 2])
        for title in ["ID", "Year", "Version", "Sales ID", "Time zone"] {
            #expect(try scales(title).isEmpty)
        }
        for last in ["-1", "2", "unknown", "nan"] {
            #expect(try scales("Count", last).isEmpty)
        }
    }

    private func sample(_ style: String) throws -> RichSurface {
        let descriptor = try #require(RichFeatureRegistry.local.first { $0.id == "dataset." + style })
        return try JSONDecoder().decode(
            RichSurface.self, from: Data(RichFeatureRegistry.exampleSurface(descriptor).utf8))
    }

    @Test func rowChartsPreserveExactValuesAndUseTheCompactTablePreview() throws {
        for style in ["donut", "range", "heatmap"] {
            let surface = try sample(style)
            let dataset = try #require(surface.datasets?.first)
            guard case .chart(let chart) = surface.blocks?.first?.payload else {
                Issue.record("Missing chart")
                continue
            }
            let plot = try #require(RichMatrixPlot(dataset, chart: chart))
            #expect(plot.rows.map(\.id) == dataset.rows.map(\.id))
            #expect(plot.rows.map(\.text) == dataset.rows.map { Array($0.values.dropFirst()) })
            #expect(plot.position(plot.minimum) == 0)
            #expect(plot.position(plot.maximum) == 1)
            if style == "donut" { #expect(plot.total == 60) }
            let source = String(decoding: try JSONEncoder().encode(surface), as: UTF8.self)
            let preview = try #require(RichResultPreview.make(RichDocument("```herm-ui\n" + source + "\n```")))
            #expect(preview.chart == nil)
            #expect(preview.dataset == dataset)
        }
    }

    @MainActor @Test func mountedHeatmapFollowsSkinChangesAndHonorsTheNotchOverride() async throws {
        _ = NSApplication.shared
        _ = DockThemeStore.shared
        let previous = DockThemeRuntime.current
        let revision = DockThemeRuntime.revision
        defer {
            DockThemeRuntime.current = previous
            DockThemeRuntime.revision = revision
        }
        let surface = try sample("heatmap")
        let dataset = try #require(surface.datasets?.first)
        guard case .chart(let chart) = surface.blocks?.first?.payload else {
            Issue.record("Missing heatmap")
            return
        }
        for destination in [DockThemeSurface.app, .cameraNotch] {
            let host = NSHostingView(
                rootView:
                    RichDatasetPlot(dataset: dataset, configuration: chart, selectedID: .constant("a"))
                    .environment(\.richGlance, true)
                    .frame(width: 480, height: 240)
                    .dockThemedRoot(surface: destination))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            func snapshot(_ skin: DockThemeID) async throws -> Data {
                DockThemeRuntime.current = skin
                DockThemeRuntime.revision &+= 1
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return try #require(bitmap.representation(using: .png, properties: [:]))
            }
            let first = try await snapshot(.mono)
            let changed = try await snapshot(.slate)
            #expect((first == changed) == (destination == .cameraNotch))
            #expect(try await snapshot(.mono) == first)
        }
    }

    @Test func invalidComparisonsUseTheWrittenFallback() throws {
        func check(_ style: String, _ values: [[String]], differentUnit: Bool = false) throws -> Bool {
            var surface = try sample(style)
            let data = try #require(surface.datasets?.first)
            var columns = data.columns
            if differentUnit { columns[1].unit = "km" }
            let rows = values.enumerated().map { RichDataset.Row(id: String($0.offset), values: $0.element) }
            surface.datasets = [.init(id: data.id, columns: columns, rows: rows)]
            return surface.validate()
        }
        #expect(try check("donut", [["A", "0"], ["B", "1"]]))
        for values in [
            [["A", "1"]], [["A", "-2"], ["B", "3"]], [["A", "0"], ["B", "0"]],
            [["A", "1e308"], ["B", "1e308"]], [["A", "1"], ["A", "2"]],
        ] {
            #expect(try !check("donut", values))
        }
        #expect(try check("range", [["A", "-3", "-3"]]))
        #expect(try !check("range", [["A", "4", "1"]]))
        #expect(try !check("range", [["A", "1", "4"]], differentUnit: true))
        #expect(try !check("heatmap", [["A", "-1e308", "0", "1e308"]]))
        #expect(try !check("heatmap", [["A", "1", "2", "3"]], differentUnit: true))
        #expect(try !check("heatmap", []))
    }
}
