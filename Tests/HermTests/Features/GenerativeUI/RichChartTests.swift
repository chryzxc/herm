import AppKit
import SwiftUI
import Testing

@testable import Herm

struct RichChartTests {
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
