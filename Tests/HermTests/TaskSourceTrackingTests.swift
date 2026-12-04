import Foundation
import Testing

@testable import Herm

@Suite("Linked GitHub task monitoring")
struct TaskSourceTrackingTests {
    private let url = "https://github.com/acme/tools/issues/42"
    private let body = "Source: https://github.com/acme/tools/issues/42\nGitHub item ID: 637\n\nOriginal description"
    private let updated = Date(timeIntervalSince1970: 1_776_686_400)

    @Test func trackingRequiresTheCanonicalHeaderAtTheStart() throws {
        let link = try #require(TaskSourceTracking.Link(body: body))
        #expect(link.url == url)
        #expect(link.itemID == 637)
        for invalid in [
            "Source: \(url)",
            "Some imported prose\n\(body)",
            body.replacingOccurrences(of: "github.com", with: "github.com.example.org"),
            body.replacingOccurrences(of: "github.com", with: "user@github.com"),
            body.replacingOccurrences(of: "/42", with: "/42?token=opaque"),
            body.replacingOccurrences(of: "/42", with: "/42/anything"),
            body.replacingOccurrences(of: "/tools/", with: "/%2e%2e/"),
            body.replacingOccurrences(of: "637", with: "0"),
        ] {
            #expect(TaskSourceTracking.Link(body: invalid) == nil)
        }
    }

    @Test func inspectorReadsOnlyNotesForItsCurrentLink() throws {
        let link = try #require(TaskSourceTracking.Link(body: body))
        let missing = TaskSourceTracking.Observation(state: .missing, revision: nil)
        let report = "GitHub source: not found or no longer accessible\nSource: \(url)\nGitHub item ID: 637"
        let open =
            "GitHub source: open\nSource: \(url)\nGitHub item ID: 637\nGitHub updated: \(updated.ISO8601Format())"
        #expect(link.observation(from: report) == missing)
        #expect(link.observation(from: open) == .init(state: .open, revision: updated))
        #expect(link.observation(from: report.replacingOccurrences(of: "/42", with: "/43")) == nil)
        #expect(link.observation(from: report.replacingOccurrences(of: "637", with: "638")) == nil)
        #expect(link.observation(from: report + "\nOther text") == nil)
    }
}
