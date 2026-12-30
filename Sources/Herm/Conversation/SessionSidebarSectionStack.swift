import SwiftUI

/// Stacks sidebar sections top to bottom. Sections that fit their fair share keep
/// their full height; longer ones split what is left and scroll on their own, so
/// one long section never pushes the others off screen. A section the user
/// resized keeps that height (capped so the others still show their headers).
struct SessionSidebarSectionStack: Layout {
    /// A user-chosen height for an open section; nil follows the automatic split.
    struct PreferredHeight: LayoutValueKey {
        static let defaultValue: CGFloat? = nil
    }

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
        let preferred = subviews.map { $0[PreferredHeight.self] }
        let minimums =
            preferred.contains { $0 != nil }
            ? subviews.map { $0.sizeThatFits(.init(width: bounds.width, height: 0)).height } : []
        let heights = Self.heights(
            ideals: ideals, available: bounds.height, preferred: preferred, minimums: minimums)
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }

    /// Resized sections take their chosen height first, never more than their
    /// content or than leaves the later sections their minimums. Water-fill the
    /// rest: anything at or under the even share keeps its ideal height, and the
    /// remaining space is split evenly among the others.
    nonisolated static func heights(
        ideals: [CGFloat], available: CGFloat, preferred: [CGFloat?] = [], minimums: [CGFloat] = []
    ) -> [CGFloat] {
        var result = ideals
        var remaining = max(available, 0)
        var open = [Int]()
        for index in ideals.indices {
            guard index < preferred.count, let chosen = preferred[index] else {
                open.append(index)
                continue
            }
            let floor = index < minimums.count ? minimums[index] : 0
            let others = minimums.indices.filter { $0 != index && ($0 > index || open.contains($0)) }
                .reduce(0) { $0 + minimums[$1] }
            result[index] = max(min(floor, remaining), min(chosen, ideals[index], remaining - others))
            remaining -= result[index]
        }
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
    /// The user-chosen height while open; nil hides the resize handle.
    var resizedHeight: Binding<CGFloat?>? = nil
    @ViewBuilder let rows: () -> Rows
    @ViewBuilder let header: Header
    @Environment(\.displayScale) private var displayScale
    @State private var height: CGFloat = 0
    @State private var dragStart: CGFloat?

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
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            height = $0
        }
        .overlay(alignment: .bottom) {
            if expanded, let resizedHeight { resizeHandle(resizedHeight) }
        }
    }

    /// Straddles the boundary with the next section. Drag to resize; double-click
    /// returns the section to the automatic split.
    private func resizeHandle(_ resized: Binding<CGFloat?>) -> some View {
        Color.clear
            .frame(height: 6)
            .contentShape(Rectangle())
            .offset(y: 3)
            .modifier(RowResizeCursor())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStart ?? height
                        dragStart = start
                        resized.wrappedValue = max(start + drag.translation.height, 0)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { resized.wrappedValue = nil })
            .accessibilityHidden(true)
    }
}

/// Mirrors `ColumnResizeCursor` for vertical splits.
private struct RowResizeCursor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.rowResize)
        } else {
            content.onContinuousHover { phase in
                if case .active = phase { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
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
        .scrollIndicators(NSScroller.preferredScrollerStyle == .legacy ? .automatic : .hidden, axes: .vertical)
        .scrollBounceBehavior(.basedOnSize)
        .coordinateSpace(name: SessionSidebarStickyBackground.coordinateSpace)
        .sidebarDropHost()
    }
}
