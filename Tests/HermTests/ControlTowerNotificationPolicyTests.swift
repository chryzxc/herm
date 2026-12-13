import Testing

@testable import Herm

struct ControlTowerNotificationPolicyTests {
    @Test func focusFiltersPriorityAndRoutineDeliverySeparately() {
        func criteria(_ kind: HermNotice.Kind, source: HermNotice.Source = .session) -> String {
            ControlTowerNotificationPolicy.focusCriteria(
                for: .init(kind: kind, source: source, profileID: nil, sourceID: "fixture", eventID: "event"))
        }
        let approval = criteria(.approval)
        let clarification = criteria(.clarification)
        let failedRoutine = criteria(.failure, source: .routine)
        let completedRoutine = criteria(.completion, source: .routine)

        let priority = ControlTowerNotificationPolicy.focusPredicate(.approvalsAndFailures, includesRoutines: true)
        #expect(priority.evaluate(with: approval))
        #expect(priority.evaluate(with: failedRoutine))
        #expect(!priority.evaluate(with: clarification))
        #expect(!priority.evaluate(with: completedRoutine))

        let noRoutines = ControlTowerNotificationPolicy.focusPredicate(.all, includesRoutines: false)
        #expect(noRoutines.evaluate(with: approval))
        #expect(noRoutines.evaluate(with: clarification))
        #expect(!noRoutines.evaluate(with: failedRoutine))
        #expect(!noRoutines.evaluate(with: completedRoutine))

        let disabled = ControlTowerNotificationPolicy.focusPredicate(.none, includesRoutines: true)
        #expect(!disabled.evaluate(with: approval))
        let defaults = ControlTowerNotificationPolicy.focusPredicate(.all, includesRoutines: true)
        #expect(defaults.evaluate(with: completedRoutine))
    }

    @Test func deduplicatesAttentionAndUsesGenericPayloads() {
        let item = AttentionItem(
            id: "a", reference: ControlReference(source: .hermesApproval, sourceID: "a"), kind: .approval,
            title: "secret prompt", detail: "raw output should not leak", createdAt: .now, state: .open,
            actions: [.approve])
        let first = ControlTowerNotificationPolicy.newlyNotifiableAttention([item], previouslyNotified: [])
        #expect(first.count == 1)
        #expect(first[0].body.contains("raw output") == false)
        #expect(
            ControlTowerNotificationPolicy.newlyNotifiableAttention([item], previouslyNotified: Set(first.map(\.id)))
                .isEmpty)
    }

    @Test func terminalStateAndCapabilityEventsAreSuppressedAfterFirstObservation() {
        let result = ControlTowerNotificationPolicy.terminalBackgroundResult(
            id: "task", succeeded: false, previouslyNotified: [])!
        #expect(result.title == "Background task failed")
        #expect(
            ControlTowerNotificationPolicy.terminalBackgroundResult(
                id: "task", succeeded: false, previouslyNotified: [result.id]) == nil)
        let degraded = ControlTowerNotificationPolicy.capabilityDegraded(
            id: "mcp", available: false, previouslyNotified: [])!
        #expect(degraded.body.contains("unavailable"))
        #expect(
            ControlTowerNotificationPolicy.capabilityDegraded(id: "mcp", available: true, previouslyNotified: []) == nil
        )
    }
}
