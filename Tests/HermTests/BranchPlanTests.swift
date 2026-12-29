import Testing

@testable import Herm

struct BranchPlanTests {
    @Test func decisionKeepsComparisonButOnlySchedulesChosenWork() {
        let first = PlanBranch(title: "Pilot", cost: "1 day", tasks: "Test")
        let other = PlanBranch(title: "Full", risk: "Delay", tasks: "Publish")
        var plan = BranchPlan(goal: "Release", branches: [first, other], decision: true)
        #expect(plan.markdown == nil)
        plan.choice = first.id
        #expect(plan.markdown?.contains("Chosen: Pilot") == true)
        #expect(plan.markdown?.contains("Risks: Delay") == true)
        #expect(plan.markdown?.contains("Publish") == false)
        plan.branches.removeFirst()
        #expect(plan.markdown == nil)
    }

    @Test func milestonesRequireDistinctNamesAndRealTasks() {
        var plan = BranchPlan(goal: "Trip", branches: [PlanBranch(title: "Route", tasks: "  ")])
        #expect(plan.markdown == nil)
        plan.branches[0].tasks = "Map\n\n Walk"
        #expect(plan.markdown == "# Trip\n\n## Route\n- [ ] Map\n- [ ] Walk")
        plan.branches.append(PlanBranch(title: " route ", tasks: "Check"))
        #expect(plan.markdown == nil)
    }
}
