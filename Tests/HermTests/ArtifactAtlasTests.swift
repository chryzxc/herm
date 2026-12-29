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
    verifyNavigation()
    verifyCardPositions()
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
    board.updateAnnotation("Check units", for: output)
    precondition(board.context.contains("Check units") && board.card(output)?.reference == "revision A")
    board.updateAnnotation("Compare units", for: output)
    precondition(!board.context.contains("Check units") && board.summary.contains("Compare units"))
    board.updateAnnotation("", for: output)
    precondition(!board.context.contains("Compare units"))
    board.cluster("Review")
    precondition(board.selected.allSatisfy { $0.group == "Review" })
    precondition(board.context.contains("revision A") && !board.context.contains("Unselected"))
    let region = board.annotate("Tighten spacing")
    precondition(region != nil && board.regionBounds(region!)?.contains(board.selected[0].center) == true)
    precondition(board.context.contains("Tighten spacing"))
    if let region {
        board.updateAnnotation("Align margins", for: region)
        precondition(board.context.contains("Align margins") && !board.context.contains("Tighten spacing"))
    }
    board.selection = [output]
    precondition(!board.context.contains("Align margins"))
    let urls = ArtifactAtlas.links(
        in: "Read [notes](https://example.org/log) and https://example.org/log. file:///private")
    precondition(urls == ["https://example.org/log"])
    board.record(.reply, from: unrelated, to: output)
    if let edge = board.edges.first(where: { $0.relation == .reply }) {
        board.unlink(edge.id)
        precondition(board.edges.contains { $0.id == edge.id })
    }
}

private func verifyCardPositions() {
    var board = ArtifactAtlas()
    let first = board.add(.chat, title: "First")
    let middle = board.add(.finding, title: "Middle")
    let last = board.add(.output, title: "Last")
    board.selection = [last, middle, first]
    let original = board
    board.remove(middle)
    board.rename(last, to: "Updated")
    board.togglePin(last)
    precondition(board.selectionOrder == [last: 0, first: 1])
    precondition(board.selected.map(\.title) == ["Updated", "First"])
    precondition(board.card(last)?.pinned == true && board.card(middle) == nil)
    precondition(original.card(last)?.title == "Last" && original.card(middle) != nil)
    board.remove(first)
    let next = board.add(.question, title: "Next")
    precondition(board.cards.map(\.id) == [last, next])
    precondition(board.card(last)?.title == "Updated" && board.card(next)?.title == "Next")
}

private func verifyNavigation() {
    var board = ArtifactAtlas()
    let root = board.add(.chat, title: "Survey")
    let child = board.add(.chat, title: "East", beside: root)
    let sibling = board.add(.chat, title: "West", beside: root)
    precondition(board.card(child)?.center.x == board.card(sibling)?.center.x)
    precondition(board.card(child)?.center.y != board.card(sibling)?.center.y)
    precondition(board.edges.isEmpty)
    let area = CGRect(x: 16, y: 16, width: 310, height: 420)
    let camera = AtlasCamera.fit(board.bounds, in: area)
    precondition(area.insetBy(dx: -0.01, dy: -0.01).contains(camera.screen(board.bounds, in: area)))
    let point = CGPoint(x: 80, y: 225)
    let world = camera.world(point, in: area)
    let enlarged = camera.zoomed(by: 1.5, at: point, in: area)
    let projected = enlarged.screen(world, in: area)
    precondition(abs(projected.x - point.x) < 0.001 && abs(projected.y - point.y) < 0.001)
    let delta = CGSize(width: -5000, height: 3000)
    let after = camera.panned(delta).screen(world, in: area)
    precondition(abs(after.x - point.x - delta.width) < 0.001)
    precondition(abs(after.y - point.y - delta.height) < 0.001)
    precondition(camera.zoomed(by: .nan, at: point, in: area) == camera)
    board.selection = [child]
    if let region = board.annotate("Edit together"), let before = board.regionBounds(region) {
        board.move(child, by: CGSize(width: -120, height: 50), scale: 0.5)
        precondition(board.regionBounds(region) == before.offsetBy(dx: -240, dy: 100))
        precondition(board.selection == [child])
        board.remove(child)
        board.move(child, by: delta, scale: 1)
        precondition(board.regionBounds(region) == nil && board.selection.isEmpty)
    } else {
        preconditionFailure("Expected a region around the selected chat")
    }
}
