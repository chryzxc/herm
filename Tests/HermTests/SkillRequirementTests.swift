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
}
