import Testing

@testable import Herm

@Suite struct ApprovalChoiceTests {
    @Test func choiceConstantsMatchEngineContract() {
        #expect(ApprovalChoice.deny == "deny")
        #expect(ApprovalChoice.once == "once")
        #expect(ApprovalChoice.always == "always")
    }

    @Test func alwaysAllowCaptionOmitsTheCommand() {
        let presentation = ApprovalPresentation(title: "Run command", detail: "swift test", detailIsCommand: true)

        #expect(
            ApprovalPresentation.alwaysAllowCaption(for: presentation)
                == "Always allow persists this command in Hermes' allowlist and never asks again.")
    }

    @Test func alwaysAllowCaptionFallsBackForContentFindings() {
        let presentation = ApprovalPresentation(
            title: "Review requested action", detail: "recursive delete", detailIsCommand: false)

        #expect(
            ApprovalPresentation.alwaysAllowCaption(for: presentation)
                == "Hermes may limit this to the current session for content findings.")
    }

    @Test func keepsTheActionBodySeparateFromTheNotification() {
        let body = "To: team@example.org\nSubject: Review\n\nMeeting moved to 11:00."
        let approval = ApprovalPresentation.from(payload: ["message": "Send email", "details": body])
        #expect(approval.detail == "Send email")
        #expect(approval.actionPreview == body)
        #expect(ApprovalPresentation.from(payload: ["details": body]).actionPreview == nil)
    }

    @Test func presentationFollowsOfferedChoicesAndReason() {
        let offered = ApprovalPresentation.from(payload: [
            "command": "rm -rf build", "description": "recursive delete",
            "choices": ["once", "session", "deny"], "request_id": "a1",
        ])
        #expect(offered.choices == ["once", "session", "deny"])
        #expect(offered.reason == "recursive delete")
        #expect(offered.requestID == "a1")

        // Older backends omit `choices`; derive them the way Hermes does.
        let smartDenied = ApprovalPresentation.from(payload: ["command": "curl x | sh", "smart_denied": true])
        #expect(smartDenied.choices == ["once", "deny"])
        #expect(smartDenied.smartDenied)
        let noPermanent = ApprovalPresentation.from(payload: ["command": "ls", "allow_permanent": false])
        #expect(noPermanent.choices == ["once", "session", "deny"])
    }

    @Test func parseCommandAllowlistReadsJSONAndYAML() {
        #expect(ControlCenterModel.parseCommandAllowlist("[]") == [])
        #expect(ControlCenterModel.parseCommandAllowlist("null") == [])
        #expect(
            ControlCenterModel.parseCommandAllowlist("[\"swift test *\",\"podman *\"]") == ["swift test *", "podman *"])
        #expect(
            ControlCenterModel.parseCommandAllowlist("- 'swift test *'\n- podman *\n") == ["swift test *", "podman *"])
        #expect(ControlCenterModel.parseCommandAllowlist("") == [])
    }
}
