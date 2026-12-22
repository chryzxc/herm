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

/// All gives each section its own viewport. Keep the header outside the scroll
/// so a tall directory is clipped at the boundary without fading its entire subtree.
struct SessionSidebarOverviewSection<Rows: View, Header: View>: View {
    let expanded: Bool
    /// A hairline above the header marks where the previous section ends.
    var divider: Color? = nil
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let header: Header
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let divider {
                // One device pixel: a half-point line vanishes on 1x displays unless it lands on a pixel row.
                Rectangle().fill(divider).frame(height: 1 / max(displayScale, 1))
                    .dockPadding(.horizontal, 12)
                    .accessibilityHidden(true)
            }
            header
                .dockPadding(.horizontal, 6)
                .fixedSize(horizontal: false, vertical: true)
            if expanded {
                SessionSidebarSectionScroll {
                    rows().dockPauseHitTestingWhileScrolling()
                }
            }
        }
    }
}

/// Shared scroll container. Views with multiple sections pin headers inside it.
struct SessionSidebarSectionScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HoverPausingScrollView(
            usesAppKitScrollPhase: true, pausesAllHitTesting: false, pausesHitTestingWhileResizing: true
        ) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) { content }
                .dockPadding(.horizontal, 6)
                .dockOverlayScroller()
        }
        .scrollBounceBehavior(.basedOnSize)
        .coordinateSpace(name: SessionSidebarStickyBackground.coordinateSpace)
        .sidebarDropHost()
    }
}
