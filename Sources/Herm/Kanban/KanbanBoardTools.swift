import SwiftUI

enum KanbanLayout: String, CaseIterable {
    case board = "Board"
    case list = "List"
}

struct KanbanBoardFilter: Equatable {
    enum Focus: String, CaseIterable {
        case all = "All tasks"
        case open = "Open"
        case attention = "Review or blocked"
        case unassigned = "Unassigned"
        case high = "High priority"
        case dependencies = "Has dependencies"

        func includes(_ task: KanbanTaskSummary) -> Bool {
            switch self {
            case .all: true
            case .open: KanbanBoardPresentation.lane(for: task.status) != .done
            case .attention: [.review, .blocked].contains(KanbanBoardPresentation.lane(for: task.status))
            case .unassigned: task.assignee?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
            case .high: TaskWorkspacePresentation.priorityLevel(task.priority) == 3
            case .dependencies: task.parentCount > 0
            }
        }
    }

    var query = ""
    var focus = Focus.all

    func apply(
        to tasks: [KanbanTaskSummary], originalIDs: [String: String] = [:],
        gatewayName: (String) -> String? = { _ in nil }
    ) -> [KanbanTaskSummary] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty && focus == .all { return tasks }
        return tasks.filter { task in
            guard focus.includes(task) else { return false }
            guard !terms.isEmpty else { return true }
            let fields: [String?] = [
                task.title, originalIDs[task.id] ?? task.id, task.assignee,
                task.boardSlug, gatewayName(task.id), task.currentStepKey, task.detail,
            ]
            return terms.allSatisfy { term in
                fields.contains { $0?.localizedStandardContains(term) == true }
            }
        }
    }
}

struct KanbanBoardTools: View {
    @Binding var filter: KanbanBoardFilter
    @Binding var layout: KanbanLayout
    let shown: Int
    let total: Int

    var body: some View {
        HStack(spacing: 8) {
            DockSearchField(
                placeholder: "Search tasks", text: $filter.query,
                accessibilityDescription: "Search titles, IDs, assignees, boards, gateways, steps and descriptions")
            Text("\(shown) of \(total)")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .monospacedDigit()
                .fixedSize()
                .accessibilityLabel("\(shown) of \(total) loaded tasks")
            DockMenu {
                ForEach(KanbanBoardFilter.Focus.allCases, id: \.self) { focus in
                    Button(focus.rawValue) { filter.focus = focus }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(filter.focus.rawValue).lineLimit(1)
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                }
                .dockHoverInset()
            }
            .buttonStyle(.dockCompact)
            DockIconButton(icon: .arrowCounterClockwise, label: "Reset task search and focus", hasBackground: false) {
                filter = KanbanBoardFilter()
            }
            .disabled(filter == KanbanBoardFilter())
            DockTabBar(options: KanbanLayout.allCases, selection: $layout, title: \.rawValue)
                .fixedSize()
        }
    }
}
