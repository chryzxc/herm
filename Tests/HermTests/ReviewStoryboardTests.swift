import Foundation
import Testing

@testable import Herm

struct ReviewStoryboardTests {
    @Test func annotationTracksTheActualCropEdgeThroughExpansion() {
        let bounds = CGSize(width: 300, height: 150)
        #expect(
            BrowserCaptureAnchor.edge(image: CGSize(width: 100, height: 150), in: bounds) == CGPoint(x: 112, y: 150))
        #expect(BrowserCaptureAnchor.edge(image: CGSize(width: 600, height: 100), in: bounds) == CGPoint(x: 12, y: 100))
        #expect(BrowserCaptureAnchor.edge(image: .zero, in: bounds) == .zero)
    }

    @Test func overviewUsesFilteredGeometryAndOriginalPatchIndexes() {
        let lines = DiffPresentation.lines("--- a\n+++ b\n@@ -4 +4 @@\n-before\n+after\n@@ -20 +20 @@\n next")
            .filter { $0.kind != .metadata }
        let map = DiffHunkMap(lines: lines)
        #expect(map.hunks.map(\.id) == [2, 5])
        #expect(map.at(fraction: -1)?.id == 2)
        #expect(map.at(fraction: 0.59)?.id == 2)
        #expect(map.at(fraction: 0.6)?.id == 5)
        #expect(map.at(fraction: 1)?.id == 5)
        #expect(map.containing(4)?.added == 1)
        #expect(map.containing(4)?.removed == 1)
        #expect(DiffHunkMap(lines: []).at(fraction: 0) == nil)
        #expect(ChangeVolume.loaded(path: "a", lines: lines, binary: false).weight == 2)
        #expect(ChangeVolume.loaded(path: "b", lines: lines, binary: true).weight == 0)
    }

    @Test func scrubbingIncludesExcludedFramesWithoutRenumberingPins() {
        let steps = [3, 1, 2].map {
            BrowserStoryStep(id: $0, title: "Pin \($0)", note: "", viewport: nil, image: nil, included: $0 != 1)
        }
        #expect(steps[0].draftNumber(in: steps) == 1)
        #expect(steps[1].draftNumber(in: steps) == nil)
        #expect(steps[2].draftNumber(in: steps) == 2)
        #expect(steps[1].scrub(in: steps, distance: -1000) == 2)
        #expect(steps[1].scrub(in: steps, distance: 1000) == 3)
        #expect(steps[1].scrub(in: steps, distance: 2) == 1)
        #expect(steps[1].scrub(in: [], distance: 90) == 1)
    }
}
