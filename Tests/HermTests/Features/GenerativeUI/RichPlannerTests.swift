import AppKit
import SwiftUI
import Testing

@testable import Herm

struct RichPlannerTests {
    let plan = RichPlanner(
        groups: ["Today", "Tomorrow"],
        items: [
            .init(id: "a", title: "Draft", group: "Today", minutes: 30),
            .init(id: "b", title: "Review", group: "Tomorrow", detail: "Check references", minutes: 15),
        ])

    @Test func writtenRequestsChooseAnEditablePlanAndRespectOtherIntents() throws {
        let feature = try #require(RichFeatureRegistry.local.first { $0.id == "planner" })
        let source = RichFeatureRegistry.exampleSurface(feature)
        for request in [
            "Plan my week", "Make a to-do list", "Daily planner", "organize these tasks",
            "Study plan", "Editable checklist", "My todos", "Grocery list",
        ] {
            #expect(RichFeatureRegistry.writtenInstructions(for: request)?.contains(source) == true, "\(request)")
        }
        for request in [
            "Build a planner app", "Fix the todo list", "Plan my week as plain text",
            "What is a planner?", "Make a packing list", "Remind me to check my todo list",
        ] {
            #expect(RichFeatureRegistry.writtenInstructions(for: request)?.contains(source) != true, "\(request)")
        }
        #expect(RichFeatureRegistry.rules.contains("planner"))
        #expect(RichBlock.Kind.planner.asksForInput)
        #expect(!RichBlock.Kind.planner.isVisual)
    }

    @Test func acceptsEmptyListsAndRejectsInvalidGroupsOrTasks() {
        #expect(RichPlanner(items: []).validate())
        #expect(plan.validate())
        #expect(!RichPlanner(groups: [], items: []).validate())
        #expect(!RichPlanner(groups: ["A", "A"], items: []).validate())
        #expect(!RichPlanner(groups: ["A"], items: plan.items).validate())
        #expect(!RichPlanner(items: [.init(id: "a", title: " ")]).validate())
        #expect(!RichPlanner(items: [.init(id: "a", title: "Read", minutes: -1)]).validate())
        #expect(!RichPlanner(items: [.init(id: "a", title: "Read"), .init(id: "a", title: "Eat")]).validate())
        let full = RichPlanner(items: (0..<100).map { .init(id: String($0), title: "Item \($0)") })
        #expect(full.validate())
        #expect(full.applying(.add("Extra", group: 0), to: .init()) == nil)
    }

    @Test func editsMoveWithTheItemAndFiltersDoNotChangeThePlan() throws {
        var draft = RichPlanner.Draft()
        func apply(_ change: RichPlanner.Change) throws {
            draft = try #require(plan.applying(change, to: draft))
        }
        try apply(.add("  Follow up  ", group: 1))
        let added = try #require(draft.added.first)
        try apply(.star(added, true))
        try apply(.edit("a", title: "New outline", minutes: 45))
        try apply(.check("a", true))
        try apply(.move("a", group: 1))
        #expect(plan.rows(draft)[0].isEmpty)
        #expect(plan.rows(draft, filter: .open)[1].map(\.title) == ["Follow up", "Review"])
        #expect(plan.rows(draft, filter: .done)[1].map(\.title) == ["New outline"])
        #expect(plan.text(draft, checkedOnly: true) == "Tomorrow\n- [x] New outline (45 min)")
        #expect(plan.text(draft).contains("- [ ] ★ Follow up"))
        try apply(.remove(added))
        try apply(.remove("a"))
        #expect(draft.added.isEmpty && draft.moved.isEmpty && draft.edits.isEmpty)
        #expect(draft.done.isEmpty && draft.starred.isEmpty)
        #expect(plan.rows(draft)[1].map(\.title) == ["Review"])
        #expect(plan.applying(.edit("b", title: "Read", minutes: 1441), to: draft) == nil)
        #expect(plan.applying(.add("Read", group: 0, minutes: 0), to: draft) == nil)
        #expect(plan.applying(.check("a", false), to: draft) == nil)
        #expect(plan.applying(.move("b", group: 2), to: draft) == nil)
        #expect(plan.applying(.add(" \n", group: 1), to: draft) == nil)
        #expect(plan.applying(.add(String(repeating: "x", count: 241), group: 1), to: draft) == nil)
        #expect(plan.items[0].title == "Draft")
    }

    @MainActor @Test func plannerControlsEditTheMountedReply() async throws {
        let app = NSApplication.shared
        let previous = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(previous, forKey: "accessibilityEnhancedUserInterface") }
        let name = "PlannerUI-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = RichArtifactPresentationState(key: "local", store: WorkspacePresentationStore(defaults: defaults))
        let host = NSHostingView(
            rootView:
                RichPlannerView(plan: plan, blockID: "list", state: state).frame(width: 280).dockThemedRoot())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func elements(_ element: AnyObject) -> [AnyObject] {
            [element] + (element.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
        }
        func press(_ label: String) async throws {
            for _ in 0..<30 {
                host.layoutSubtreeIfNeeded()
                if let button = elements(host).first(where: {
                    $0.accessibilityLabel?() == label || $0.accessibilityTitle?() == label
                }) {
                    try #require(button.accessibilityPerformPress?() == true)
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let names = elements(host).compactMap { $0.accessibilityLabel?() ?? $0.accessibilityTitle?() }
            Issue.record("No planner control named \(label) among \(names)")
        }
        try await press("Star Draft")
        #expect(state.snapshot.planners["list"]?.starred == ["a"])
        try await press("Draft")
        #expect(state.snapshot.planners["list"]?.done == ["a"])
        try await press("Add item to Today")
        try await press("Cancel")
        #expect(state.snapshot.planners["list"]?.added.isEmpty == true)
    }

    @MainActor @Test func onlyDraftChangesPersistAndSelectionSharesOnlyCheckedItems() throws {
        let name = "Planner-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WorkspacePresentationStore(defaults: defaults)
        let state = RichArtifactPresentationState(key: "first", store: store)
        let surface = RichSurface(
            version: 2, id: "plan", title: "My plan", fallback: "Review", kind: .native,
            blocks: [.init(type: .planner, id: "list", payload: .planner(plan))])
        #expect(state.updatePlanner(plan, blockID: "list", change: .edit("a", title: "Intro", minutes: 30)))
        #expect(state.updatePlanner(plan, blockID: "list", change: .check("a", true)))
        #expect(state.selectionText(in: surface) == "Checked locally\nToday\n- [x] Intro (30 min)")
        #expect(state.snapshot.planners["other"] == nil)
        let restored = RichArtifactPresentationState(key: "first", store: store)
        #expect(restored.snapshot == state.snapshot)
        #expect(RichArtifactPresentationState(key: "second", store: store).snapshot.planners.isEmpty)
        let stored = try #require(store.defaultsData("rich-state:first"))
        #expect(!String(decoding: stored, as: UTF8.self).contains("Check references"))
        #expect(surface.plainText.contains("Draft"))
        #expect(!surface.plainText.contains("Intro"))
        restored.reset()
        #expect(RichArtifactPresentationState(key: "first", store: store).snapshot.planners.isEmpty)
        #expect(
            try JSONDecoder().decode(RichArtifactPresentationState.Snapshot.self, from: Data("{}".utf8)).planners
                .isEmpty)
    }
}
