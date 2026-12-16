import SwiftUI

extension EnvironmentValues {
    /// The pane already limits how often its content sees a new size.
    @Entry var dockPanePacesLayout = false
}

enum DockPaneResizePace: Int {
    case richContent = 60
    case sidebar = 120
}

/// Split chats share the fast tick grid, but cold text layout runs on separate ticks.
struct DockPaneResizeLane {
    let index: Int
    let count: Int

    /// A divider is identified by the column to its right. Only its neighbors
    /// trade width. An outer resize changes the available space for every column.
    static func column(_ index: Int, count: Int, divider: Int?) -> Self? {
        guard count > 1 else { return nil }
        guard let divider, divider > 0, divider < count else { return Self(index: index, count: count) }
        guard index == divider - 1 || index == divider else { return nil }
        return Self(index: index - divider + 1, count: 2)
    }
}

/// Interactive widths must not drop to the decorative clock's one-Hz cadence.
struct DockPaneResizeSchedule: TimelineSchedule {
    let pace: DockPaneResizePace
    let paused: Bool
    var lane: DockPaneResizeLane?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if paused { return AnyIterator([startDate].makeIterator()) }
        let rate = Double(lane == nil ? pace.rawValue : DockPaneResizePace.sidebar.rawValue)
        let stride = Double(lane?.count ?? 1)
        let phase = Double(lane?.index ?? 0)
        // Both rates share the same tick grid without a dependency on app-wide animation visibility.
        var tick = ((startDate.timeIntervalSinceReferenceDate * rate - phase) / stride).rounded(.down) * stride + phase
        return AnyIterator {
            defer { tick += stride }
            return Date(timeIntervalSinceReferenceDate: tick / rate)
        }
    }
}

/// The clip follows the pointer on every frame. Content catches up on the
/// shared clock during the gesture and gets the exact bounds on release.
struct DockPaneViewport<Content: View>: View {
    var retainedWidth: CGFloat?
    var resizePace: DockPaneResizePace = .richContent
    var resizeLane: DockPaneResizeLane?
    @ViewBuilder let content: Content
    @Environment(\.dockHostResizing) private var isResizing
    @Environment(\.dockPanePacesLayout) private var ancestorPacesLayout

    var body: some View {
        let pacesResize = isResizing && (!ancestorPacesLayout || resizeLane != nil)
        return TimelineView(DockPaneResizeSchedule(pace: resizePace, paused: !pacesResize, lane: resizeLane)) {
            timeline in
            DockPaneViewportLayout(
                resizeTick: pacesResize ? timeline.date : nil, retainedWidth: retainedWidth
            ) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.dockPanePacesLayout, isResizing || ancestorPacesLayout)
            }
        }
    }
}

/// Hold the newest offered size once per tick, not once per pointer event.
struct DockPaneLayoutSample {
    private var observedTick: Date?
    private var appliedTick: Date?
    private var size: CGSize?
    private var placementInterval: TimeInterval = 0
    private(set) var acceptedNewSize = false

    mutating func recordPlacement(seconds: TimeInterval) {
        // Leave time for input and drawing when a child takes several frames to place.
        placementInterval = min(1.0 / 15, seconds * 2)
    }

    mutating func resolve(_ offered: CGSize, resizeTick: Date?) -> CGSize {
        acceptedNewSize = false
        guard let resizeTick else {
            observedTick = nil
            appliedTick = nil
            placementInterval = 0
            size = offered
            return offered
        }
        let previousTick = observedTick
        observedTick = resizeTick
        if let size {
            // A parent layout can arrive after an unchanged lane tick.
            // Consume that tick even when there was no new width to apply.
            guard let previousTick, resizeTick > previousTick else { return size }
            if let appliedTick, resizeTick.timeIntervalSince(appliedTick) + 0.000_001 < placementInterval {
                return size
            }
        }
        if offered.width > 0, offered.height > 0, offered != size {
            acceptedNewSize = true
            appliedTick = resizeTick
            size = offered
        }
        return size ?? offered
    }
}

private struct DockPaneViewportLayout: Layout {
    let resizeTick: Date?
    let retainedWidth: CGFloat?

    func makeCache(subviews: Subviews) -> DockPaneLayoutSample { DockPaneLayoutSample() }

    // Child updates don't change the last committed size.
    func updateCache(_ cache: inout DockPaneLayoutSample, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout DockPaneLayoutSample) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout DockPaneLayoutSample
    ) {
        let allocated = CGSize(width: retainedWidth ?? bounds.width, height: bounds.height)
        let size = cache.resolve(allocated, resizeTick: resizeTick)
        let start = cache.acceptedNewSize ? CACurrentMediaTime() : nil
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
        }
        if let start, size == allocated { cache.recordPlacement(seconds: CACurrentMediaTime() - start) }
    }
}
