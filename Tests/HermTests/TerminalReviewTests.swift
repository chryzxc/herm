import Foundation
#if !PREVIEW_CHECKS
import Testing
@testable import Herm

struct TerminalReviewTests {
    @Test func literalHitsAndPrivacy() { checkTerminalReview() }
}
#else
@main
struct TerminalCheck {
    static func main() {
        checkTerminalReview()
        print("Terminal review checks passed")
    }
}
#endif

private func checkTerminalReview() {
    var index = TerminalReviewIndex()
    index.update("🦊 a.* a.*\nerror: failed\n", query: "a.*", errors: false)
    precondition(index.matches.count == 2)
    index.move(-1)
    let second = index.selected
    index.update("🦊 a.* a.*\nerror: failed\na.*", query: "a.*", errors: false)
    precondition(index.selected == second && index.matches.count == 3)
    index.move(1)
    precondition(index.position == 2)
    index.move(1)
    precondition(index.position == 0)
    index.update("ok\nerror: failed\n0 errors\nFatal: no\n", query: "", errors: true)
    precondition(index.matches.count == 2)
    precondition(TerminalPin.allowed("git status"))
    for unsafe in ["git status\r", "git status\n", "export KEY=value", "curl -H Authorization", "git status; ls"] {
        precondition(!TerminalPin.allowed(unsafe))
    }
    let snapshot = TerminalReviewIndex.snapshot("private line\nerror: private line")
    precondition(!snapshot.contains("private") && snapshot.contains("Error"))
}
