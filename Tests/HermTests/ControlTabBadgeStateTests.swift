import Foundation
import Testing

@testable import Herm

struct ControlTabBadgeStateTests {
    @Test func keepsDailyWorkInThePrimaryNavigationAndGroupsSupportingViews() {
        #expect(ControlTab.primaryNavigation == [.kanban])
        #expect(ControlTab.sessionNavigation == [.changes])
        #expect(ControlTab.workspaceNavigation == [.projects])
        #expect(ControlTab.toolsNavigation == [.automations, .search, .officePreview, .core])
        #expect(
            ControlTab.globalNavigation.map(\.rawValue) == [
                "Tasks", "Kanban", "Projects", "Integrations", "Quota", "Usage", "Calendar",
            ])
        #expect(Set(ControlTab.globalNavigation + ControlTab.secondaryNavigation) == Set(ControlTab.allCases))
    }

    @Test func badgesOnlyChanges() {
        let badges = ControlTabBadgeState.make(changeCount: 3)

        #expect(badges.count(for: .changes) == 3)
        #expect(badges.count(for: .kanban) == 0)
        #expect(badges.isUrgent(for: .changes))
        #expect(ControlTab(rawValue: "Bots") == nil)
        #expect(DockRailDestination.bots.tab == nil)
    }

    @Test func botsRailIconHasEyesButNoMouth() {
        let icon = DockRailDestination.bots.icon
        let outline = icon.cgPath()
        let selected = icon.cgPath(.fill)
        let eye = CGPoint(x: 84, y: 108)
        let mouth = CGPoint(x: 128, y: 140)
        #expect(outline.contains(eye) && !selected.contains(eye))
        #expect(!outline.contains(mouth) && selected.contains(mouth))
    }
}
