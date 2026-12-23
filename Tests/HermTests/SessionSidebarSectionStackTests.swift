import CoreGraphics
import Testing

@testable import Herm

@Suite("Sidebar section stack")
struct SessionSidebarSectionStackTests {
    @Test func everythingFitsKeepsIdealHeights() {
        #expect(SessionSidebarSectionStack.heights(ideals: [40, 100, 40], available: 600) == [40, 100, 40])
    }

    @Test func shortSectionsKeepTheirHeightAndLongOnesSplitTheRest() {
        // Two headers keep 40pt each; the two long sections share the remaining 520pt.
        let heights = SessionSidebarSectionStack.heights(ideals: [40, 900, 40, 2_000], available: 600)
        #expect(heights == [40, 260, 40, 260])
    }

    @Test func sectionsLongerThanTheirShareSplitEvenly() {
        #expect(SessionSidebarSectionStack.heights(ideals: [40, 300, 5_000], available: 600) == [40, 280, 280])
    }

    @Test func noSpaceGivesZeroHeights() {
        #expect(SessionSidebarSectionStack.heights(ideals: [40, 100], available: 0) == [0, 0])
    }

    @Test func resizedSectionKeepsItsHeightAndOthersSplitTheRest() {
        let heights = SessionSidebarSectionStack.heights(
            ideals: [900, 2_000], available: 600, preferred: [150, nil], minimums: [30, 30])
        #expect(heights == [150, 450])
    }

    @Test func resizedSectionLeavesOtherHeadersRoom() {
        let heights = SessionSidebarSectionStack.heights(
            ideals: [900, 2_000, 40], available: 600, preferred: [nil, 1_000, nil], minimums: [30, 30, 30])
        #expect(heights == [30, 540, 30])
    }
}
