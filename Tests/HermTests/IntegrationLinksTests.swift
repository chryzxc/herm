import Testing
@testable import Herm

struct IntegrationLinksTests {
    @Test func grantAndPolicyCoverage() {
        let access = IntegrationAccess(["granted_scopes": ["files.read", "not a scope", "url?x=y", "files.read"]])
        #expect(access.allowed == nil)
        #expect(access.connected == nil)
        #expect(access.scopes == ["files.read"])
    }

    @Test func onlyExactScopedReferences() {
        let job = IntegrationRoutine(id: "1", name: "Daily", schedule: "Daily", enabled: true,
                                     toolsets: ["files"], skills: ["summary"])
        #expect(job.uses("files", skill: false))
        #expect(!job.uses("file", skill: false))
        #expect(!job.uses("files", skill: true))
    }
}
