import CoreGraphics
import Foundation

#if !ATLAS_CHECK
    import XCTest
    @testable import Herm

    final class ArtifactAtlasTests: XCTestCase {
        func testSelectionAndCitations() { verifyAtlas() }
    }
#else
    @main
    struct AtlasCheck {
        static func main() { verifyAtlas() }
    }
#endif

private func verifyAtlas() {
    var board = ArtifactAtlas()
    let claim = board.add(.finding, title: "Lower latency")
    let source = board.add(.source, title: "Trial", excerpt: "14 ms", reference: "report #4")
    let unrelated = board.add(.question, title: "Unselected")
    board.selection = [source, claim]
    board.connect(.manual)
    precondition(board.unsourced == [claim])
    board.connect(.supports)
    precondition(board.unsourced.isEmpty && board.summary.contains("report #4"))
    precondition(!board.summary.contains("Unselected"))
    board.connect(.contradicts)
    precondition(board.summary.contains("Contradicts") && !board.summary.contains("Supports"))
    board.selection = [claim]
    precondition(board.summary.contains("Contradicts") && board.summary.contains("14 ms"))
    board.selection = [source, unrelated]
    board.connect(.supports)
    precondition(board.edges.count == 1)
    board.remove(source)
    precondition(board.edges.isEmpty && board.unsourced == [claim])
    let output = board.add(.output, title: "Chart", reference: "revision A")
    board.selection = [output, claim]
    board.cluster("Review")
    precondition(board.selected.allSatisfy { $0.group == "Review" })
    precondition(board.context.contains("revision A") && !board.context.contains("Unselected"))
    let region = board.annotate("Tighten spacing")
    precondition(region != nil && board.regionBounds(region!)?.contains(board.selected[0].center) == true)
    precondition(board.context.contains("Tighten spacing"))
    board.selection = [output]
    precondition(!board.context.contains("Tighten spacing"))
    let urls = ArtifactAtlas.links(
        in: "Read [notes](https://example.org/log) and https://example.org/log. file:///private")
    precondition(urls == ["https://example.org/log"])
    board.record(.reply, from: unrelated, to: output)
    if let edge = board.edges.first(where: { $0.relation == .reply }) {
        board.unlink(edge.id)
        precondition(board.edges.contains { $0.id == edge.id })
    }
}
