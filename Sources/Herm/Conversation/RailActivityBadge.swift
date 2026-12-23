import Combine
import SwiftUI

@MainActor
private final class RailActivityBadgeModel: ObservableObject {
    @Published private(set) var count = 0
    /// Kanban only: the lane the marker reports.
    @Published private(set) var lane: KanbanLane?
    private var subscription: AnyCancellable?

    init(item: DockRailItem, control: ControlCenterModel, pullRequests: PullRequestCenterModel) {
        let updates: AnyPublisher<Int, Never>
        switch item {
        case .builtIn(.github):
            updates = pullRequests.$changedIDs.map(\.count).eraseToAnyPublisher()
        case .builtIn(.kanban):
            subscription = control.$globalKanbanTasks.combineLatest(control.$globalKanbanIsCurrent)
                .map { tasks, current in
                    current ? KanbanBoardPresentation.railAttention(statuses: tasks.map(\.status)) : nil
                }
                .removeDuplicates { $0?.lane == $1?.lane && $0?.count == $1?.count }
                .sink { [weak self] attention in
                    guard let self else { return }
                    if self.lane != attention?.lane { self.lane = attention?.lane }
                    if self.count != (attention?.count ?? 0) { self.count = attention?.count ?? 0 }
                }
            return
        case .builtIn(.tasks):
            updates = control.$globalKanbanTasks.combineLatest(
                control.$globalKanbanIsCurrent, control.taskLinks.$parks, control.taskLinks.$failures
            ).map { tasks, current, parks, failures in
                guard current else { return 0 }
                return tasks.count { task in
                    TaskWorkspacePresentation.includes(task, in: .inbox)
                        && (parks[task.taskIdentity] == nil || failures.contains(task.taskIdentity))
                }
            }.eraseToAnyPublisher()
        default:
            return
        }
        subscription = updates.removeDuplicates().sink { [weak self] count in
            guard let self, self.count != count else { return }
            self.count = count
        }
    }
}

struct RailActivityBadge<Content: View>: View {
    @StateObject private var source: RailActivityBadgeModel
    let item: DockRailItem
    let title: String
    let style: DockThemePalette
    @ViewBuilder let content: () -> Content

    init(
        item: DockRailItem, title: String, control: ControlCenterModel, pullRequests: PullRequestCenterModel,
        style: DockThemePalette, @ViewBuilder content: @escaping () -> Content
    ) {
        _source = StateObject(
            wrappedValue: RailActivityBadgeModel(item: item, control: control, pullRequests: pullRequests))
        self.item = item
        self.title = title
        self.style = style
        self.content = content
    }

    var body: some View {
        content()
            .overlay(alignment: .topTrailing) {
                if source.count > 0 { marker.allowsHitTesting(false).accessibilityHidden(true) }
            }
            .help(source.count > 0 ? "\(title), \(summary)" : title)
            .accessibilityValue(source.count > 0 ? summary : "")
    }

    @ViewBuilder private var marker: some View {
        if item == .builtIn(.github) {
            UnreadCountPill(label: source.count > 99 ? "99+" : source.count.formatted())
                .dockPadding(1)
                .offset(y: -6)
        } else {
            Circle()
                .fill(item == .builtIn(.tasks) ? style.warning : (source.lane?.tone ?? .working).color(in: style.theme))
                .frame(width: 7, height: 7)
                .dockPadding(7)
        }
    }

    private var summary: String {
        switch item {
        case .builtIn(.github): "\(source.count) updated pull requests"
        case .builtIn(.tasks): "\(source.count) tasks need attention"
        default:
            switch source.lane {
            case .blocked: "\(source.count) Kanban task\(source.count == 1 ? "" : "s") blocked"
            case .review: "\(source.count) Kanban task\(source.count == 1 ? "" : "s") in review"
            default: "\(source.count) Kanban task\(source.count == 1 ? "" : "s") running"
            }
        }
    }
}
