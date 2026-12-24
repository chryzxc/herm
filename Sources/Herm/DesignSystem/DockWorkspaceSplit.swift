import AppKit
import SwiftUI

/// The desktop shell's panes share the window's SwiftUI graph. Their widths come
/// from the shell, so scrolling a pane needs no second hosting view or constraint pass.
struct DockWorkspaceSplit<Leading: View, Trailing: View>: View {
    let leading: Leading
    let trailing: Trailing
    var leadingFraction: CGFloat = 0.30
    var initialLeadingWidth: CGFloat?
    let minimumLeadingWidth: CGFloat
    var maximumLeadingWidth: CGFloat?
    let minimumTrailingWidth: CGFloat
    var liveMinimumLeadingWidth: (@MainActor () -> CGFloat)?
    var liveMinimumTrailingWidth: (@MainActor () -> CGFloat)?
    var leadingWidth: Binding<CGFloat>?
    var leadingResizePace: DockPaneResizePace = .richContent
    var isLeadingCollapsed = false
    var isTrailingCollapsed = false
    /// When set, dragging the divider past the leading minimum fades the leading pane out,
    /// and releasing it far enough collapses the pane so the trailing pane takes the width.
    var onCollapseLeading: (() -> Void)?

    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.dockHostResizing) private var hostResizing
    @Environment(\.dockShellToolbarHeight) private var toolbarHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var adjustedWidth: CGFloat?
    @State private var dragOffset: CGFloat = 0
    @State private var dividerUpdates = DockDividerUpdates()
    @GestureState private var isDragging = false

    var body: some View {
        let dividerWidth = DockLayout.paneDivider
        let leadingMinimum = liveMinimumLeadingWidth?() ?? minimumLeadingWidth
        let trailingMinimum = liveMinimumTrailingWidth?() ?? minimumTrailingWidth
        return GeometryReader { geometry in
            let hidesTrailing = isTrailingCollapsed && !isLeadingCollapsed
            let hasDivider = !isLeadingCollapsed && !hidesTrailing
            let dividedWidth = max(0, geometry.size.width - dividerWidth)
            let available = hasDivider ? dividedWidth : geometry.size.width
            let limits = leadingLimits(available: dividedWidth, leading: leadingMinimum, trailing: trailingMinimum)
            let preferred =
                leadingWidth?.wrappedValue ?? adjustedWidth ?? initialLeadingWidth ?? geometry.size.width
                * leadingFraction
            let start = min(max(preferred, limits.lowerBound), limits.upperBound)
            let dragFloor = onCollapseLeading == nil ? limits.lowerBound : 0
            let dragged = min(max(start + dragOffset, dragFloor), limits.upperBound)
            // Past its minimum the leading pane keeps its layout width, clipped, and fades out.
            let overshoot = !isLeadingCollapsed && dragged < limits.lowerBound
            let visibleLeadingWidth = hidesTrailing ? available : dragged
            let leadingExtent = isLeadingCollapsed ? 0 : visibleLeadingWidth
            let trailingExtent = available - leadingExtent
            // The split already knows every width. A stack would query the
            // panes' intrinsic widths again whenever their content lays out.
            DockWorkspaceSplitPlacement(
                leading: leadingExtent, divider: hasDivider ? dividerWidth : 0,
                trailing: trailingExtent, height: geometry.size.height
            ) {
                pane(
                    leading, hiddenWidth: isLeadingCollapsed ? start : nil,
                    retainedWidth: overshoot ? limits.lowerBound : nil, resizePace: leadingResizePace
                )
                .opacity(overshoot && limits.lowerBound > 0 ? Double(dragged / limits.lowerBound) : 1)
                if hasDivider {
                    divider(position: start, limits: limits, floor: dragFloor)
                }
                pane(trailing, hiddenWidth: hidesTrailing ? dividedWidth - start : nil)
            }
            .environment(\.dockHostResizing, hostResizing || isDragging)
            .animation(nil, value: isLeadingCollapsed)
            .animation(nil, value: isTrailingCollapsed)
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { discardDrag() }
        }
        .onDisappear { discardDrag() }
    }

    private func pane<Content: View>(
        _ content: Content, hiddenWidth: CGFloat?, retainedWidth: CGFloat? = nil,
        resizePace: DockPaneResizePace = .richContent
    ) -> some View {
        let collapsed = hiddenWidth != nil
        return DockPaneViewport(retainedWidth: hiddenWidth ?? retainedWidth, resizePace: resizePace) {
            content
                .environment(\.dockHostVisible, hostVisible && !collapsed)
        }
        .clipped()
        .allowsHitTesting(!collapsed)
        .accessibilityHidden(collapsed)
        .disabled(collapsed)
    }

    private func divider(position: CGFloat, limits: ClosedRange<CGFloat>, floor: CGFloat) -> some View {
        Color.dockBorder
            .padding(.top, toolbarHeight)
            .frame(width: DockLayout.paneDivider)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .modifier(ColumnResizeCursor())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($isDragging) { _, dragging, _ in dragging = true }
                            .onChanged { value in
                                let width = min(max(position + value.translation.width, floor), limits.upperBound)
                                let offset = width - position
                                dividerUpdates.submit {
                                    if dragOffset != offset { dragOffset = offset }
                                }
                            }
                            .onEnded { value in
                                let width = position + value.translation.width
                                if let onCollapseLeading, width < limits.lowerBound * 0.6 {
                                    discardDrag()
                                    onCollapseLeading()
                                    return
                                }
                                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.2)) {
                                    discardDrag()
                                    setWidth(width, within: limits)
                                }
                            }
                    )
                    .accessibilityElement()
                    .accessibilityLabel("Resize workspace panes")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: setWidth(position + 20, within: limits)
                        case .decrement: setWidth(position - 20, within: limits)
                        @unknown default: break
                        }
                    }
            }
            .zIndex(1)
    }

    private func discardDrag() {
        dividerUpdates.cancel()
        dragOffset = 0
    }

    private func leadingLimits(available: CGFloat, leading: CGFloat, trailing: CGFloat) -> ClosedRange<CGFloat> {
        let minimum = min(leading, available)
        let maximum = max(minimum, available - trailing)
        return minimum...max(minimum, min(maximum, maximumLeadingWidth ?? maximum))
    }

    private func setWidth(_ width: CGFloat, within limits: ClosedRange<CGFloat>) {
        let width = min(max(width, limits.lowerBound), limits.upperBound)
        if let leadingWidth {
            leadingWidth.wrappedValue = width
        } else {
            adjustedWidth = width
        }
    }
}

private struct DockWorkspaceSplitPlacement: Layout {
    let leading: CGFloat
    let divider: CGFloat
    let trailing: CGFloat
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: leading + divider + trailing, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = divider > 0 ? [leading, divider, trailing] : [leading, trailing]
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(
                at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: height))
            x += width
        }
    }
}
