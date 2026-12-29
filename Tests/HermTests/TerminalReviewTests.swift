import Foundation

#if !PREVIEW_CHECKS
    import Testing
    @testable import Herm

    struct TerminalReviewTests {
        @Test func literalHitsAndPrivacy() { checkTerminalReview() }

        @Test func comparesOnlyTheMatchingWorkspaceAndNonCredentialFields() {
            var settings = GatewayConnectionSettings()
            settings.mode = .ssh
            settings.sshHost = "example.org"
            settings.sshKeyPath = "omitted-path"
            settings.sshUser = "omitted-user"
            let workspace = HermesSessionWorkspace(cwd: "/demo", branch: "topic", terminalBackend: "local")
            let current = TerminalEnvironment(settings: settings, directory: "/demo", workspace: workspace)
            let other = TerminalEnvironment(settings: settings, directory: "/other", workspace: workspace)
            #expect(current.branch == "topic" && other.branch == "Not reported")
            #expect(!String(describing: current.compared(to: other)).contains("omitted-"))
        }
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
    index.update("old\nhit\nhit", query: "hit", errors: false)
    index.move(1)
    index.update("hit\nhit\nnew", query: "hit", errors: false, offset: 4)
    precondition(index.position == 1 && index.selected?.location == 4)
    index.update("ok\nerror: failed\n0 errors\nFatal: no\n", query: "", errors: true)
    precondition(index.matches.count == 2)
    index.update("TypeError: missing\n0 failed\nRuntimeException: bad state\n", query: "", errors: true)
    precondition(index.matches.count == 2 && index.selected?.location == 0)
    precondition(TerminalPin.allowed("git status"))
    for unsafe in ["git status\r", "git status\n", "export KEY=value", "curl -H Authorization", "git status; ls"] {
        precondition(!TerminalPin.allowed(unsafe))
    }
    let snapshot = TerminalReviewIndex.snapshot("private line\nerror: private line")
    precondition(!snapshot.contains("private") && snapshot.contains("Error"))
}
