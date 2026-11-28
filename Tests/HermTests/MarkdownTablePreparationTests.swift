import AppKit
import Testing

@testable import Herm

@MainActor
struct MarkdownTablePreparationTests {
    @Test(arguments: [40, 100]) func tableStylingAdvancesInBoundedSteps(rows: Int) async throws {
        let source =
            "| Head | Link | Empty | D | E | F |\n|---|---|---|---|---|---|\n"
            + (0..<rows).map { "| **row \($0)** | [safe](https://example.invalid) | | d | e | f |" }
            .joined(separator: "\n")
        let prepared = try #require(await Task.detached { MarkdownPreparedTable.prepare(source) }.value)
        let styler = NativeMarkdownTableStyler(prepared, palette: NativeMarkdownPalette())
        var steps = 0
        while !styler.isFinished {
            let previous = styler.cursor
            styler.advance()
            #expect(styler.cursor > previous && styler.cursor - previous <= 12)
            steps += 1
        }
        #expect(steps > 1)
        let output = styler.output().string
        #expect(output.string.contains("row 0"))
        #expect(!output.string.hasSuffix("\n"))
        var links = 0
        output.enumerateAttribute(.link, in: NSRange(location: 0, length: output.length)) { value, _, _ in
            if value != nil { links += 1 }
        }
        #expect(links == rows)
    }
}
