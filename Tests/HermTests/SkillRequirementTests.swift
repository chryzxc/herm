import Testing

@testable import Herm

struct SkillRequirementTests {
    @Test func onlyCompleteDeclaredLists() {
        let preview = """
            ---
            required_skills: [base, base, '../bad']
            requires:
              tools:
                - check
              bins: [utility]
            ---
            required_skills: [example]
            """
        #expect(SkillRequirement.parse(preview).map(\.name) == ["base", "check", "utility"])
        #expect(SkillRequirement.parse("---\nrequired_skills: [missing]").isEmpty)
    }

    @Test func declarationAndInventoryEvidence() throws {
        let items = SkillRequirement.parse(
            "---\nrequired_tools: [read]\nrequires:\n  tools: [read]\n  toolsets: [read]\n  bins: [read]\n---")
        #expect(items.map(\.field) == ["required_tools", "requires.toolsets", "requires.bins"])
        let tool = try #require(items.first { $0.kind == .tool })
        let toolset = try #require(items.first { $0.kind == .toolset })
        let command = try #require(items.first { $0.kind == .binary })
        let disabled = WorkflowToolset(
            id: "read", label: "Read", detail: "", enabled: false, configured: true, tools: ["read"])
        let setup = WorkflowToolset(
            id: "files", label: "Files", detail: "", enabled: true, configured: false, tools: ["read"])
        let enabled = WorkflowToolset(
            id: "docs", label: "Docs", detail: "", enabled: true, configured: true, tools: ["read"])
        let inventory = SkillInventory(skills: nil, toolsets: [disabled, setup, enabled])
        #expect(inventory.providers(tool) == [disabled, setup, enabled])
        #expect(inventory.status(tool) == .enabled)
        #expect(inventory.status(toolset) == .disabled)
        #expect(inventory.status(command) == .unknown)
        #expect(SkillInventory(skills: nil, toolsets: [disabled, setup]).status(tool) == .setup)
        #expect(SkillInventory(skills: nil, toolsets: []).status(tool) == .unlisted)
        #expect(SkillInventory(skills: nil, toolsets: nil).status(tool) == .unavailable)
        #expect(SkillInventory(skills: nil, toolsets: nil, checkingTools: true).status(tool) == .checking)
    }

    @Test func nestedReturnRestoresEvidenceAndStopsCycles() throws {
        let parent = SkillRequirement(kind: .skill, name: "parent", field: "required_skills")
        let child = SkillRequirement(kind: .skill, name: "child", field: "required_skills")
        let installed = WorkflowIntegrationItem(id: "child", detail: "", installed: true, enabled: false)
        #expect(SkillInventory(skills: [installed], toolsets: nil).status(child) == .disabled)
        #expect(SkillInventory(skills: [], toolsets: nil).status(child) == .missing)
        #expect(SkillInventory(skills: nil, toolsets: nil).status(child) == .unavailable)
        var trace = SkillTrace()
        trace.follow(parent, root: "parent")
        #expect(trace.steps.isEmpty)
        trace.follow(parent, root: "root")
        try #require(trace.steps.count == 1)
        trace.steps[0].preview = "---\nrequired_skills: [child]\n---"
        trace.follow(child, root: "root")
        trace.follow(parent, root: "root")
        #expect(trace.steps.map(\.item) == [parent, child])
        trace.back()
        #expect(trace.selection == child)
        #expect(SkillRequirement.parse(trace.steps.last?.preview ?? "") == [child])
        trace.back()
        #expect(trace.selection == parent)
        #expect(trace.steps.isEmpty)
    }
}
