import SwiftUI

/// Stacks sidebar sections top to bottom. Sections that fit their fair share keep
/// their full height; longer ones split what is left and scroll on their own, so
/// one long section never pushes the others off screen.
struct SessionSidebarSectionStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // The window supplies both dimensions during live resize. Only placement
        // needs the ideal section heights in that case.
        if let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite {
            return CGSize(width: width, height: height)
        }
        let ideals = subviews.map { $0.sizeThatFits(.init(width: proposal.width, height: nil)) }
        return CGSize(
            width: proposal.width ?? ideals.map(\.width).max() ?? 0,
            height: proposal.height ?? ideals.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideals = subviews.map { $0.sizeThatFits(.init(width: bounds.width, height: nil)).height }
        var y = bounds.minY
        for (subview, height) in zip(subviews, Self.heights(ideals: ideals, available: bounds.height)) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }

    /// Water-fill: anything at or under the even share keeps its ideal height,
    /// and the remaining space is split evenly among the rest.
    nonisolated static func heights(ideals: [CGFloat], available: CGFloat) -> [CGFloat] {
        var result = ideals
        var remaining = max(available, 0)
        var open = Array(ideals.indices)
        while !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            let fits = open.filter { ideals[$0] <= share }
            guard !fits.isEmpty else {
                for index in open { result[index] = share }
                break
            }
            for index in fits { remaining -= ideals[index] }
            open.removeAll { fits.contains($0) }
        }
        return result
    }
}

/// One sidebar section in its own scroll view, with its header pinned at the top.
struct SessionSidebarSectionScroll<Content: View>: View {
    /// True when the scroll holds one section, so its header always leads the viewport.
    var holdsOneSection = false
    @ViewBuilder let content: Content

    var body: some View {
        HoverPausingScrollView(
            usesAppKitScrollPhase: true, pausesAllHitTesting: false, pausesHitTestingWhileResizing: true
        ) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) { content }
                .dockPadding(.horizontal, 6)
                .dockOverlayScroller()
        }
        .environment(\.sessionSidebarHeaderLeadsScroll, holdsOneSection)
        .scrollBounceBehavior(.basedOnSize)
        .coordinateSpace(name: SessionSidebarStickyBackground.coordinateSpace)
    }
}
