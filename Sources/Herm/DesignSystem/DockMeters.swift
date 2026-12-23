import SwiftUI

/// One item's span on a time axis shared with its siblings. Only running spans carry a sweep.
struct DockLaneBar: View {
    /// Fractions of the shared axis; nil draws the empty track.
    let range: ClosedRange<Double>?
    let tint: Color
    var isRunning = false

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.dockBorderLight)
            if let range {
                let width = max(3, (range.upperBound - range.lowerBound) * proxy.size.width)
                Capsule().fill(tint)
                    .overlay {
                        if isRunning {
                            DockLayerMotion(
                                kind: .sweep(period: 1.8, fraction: 0.35, clamp: 0...80), color: .white.opacity(0.5)
                            )
                            .clipShape(Capsule())
                        }
                    }
                    .frame(width: width)
                    .offset(x: min(range.lowerBound * proxy.size.width, proxy.size.width - width))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// Parts of a known total, such as checks by result or plan steps by state.
struct DockSegmentMeter: View {
    struct Segment: Equatable {
        let count: Int
        let state: DockStatusIconState
    }

    let segments: [Segment]

    var body: some View {
        let shown = segments.filter { $0.count > 0 }
        let total = CGFloat(shown.reduce(0) { $0 + $1.count })
        GeometryReader { proxy in
            let room = max(0, proxy.size.width - CGFloat(max(0, shown.count - 1)) * 2)
            HStack(spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, segment in
                    Capsule()
                        .fill(
                            [.pending, .closed, .unknown].contains(segment.state)
                                ? Color.dockBorderLight : segment.state.color
                        )
                        .frame(width: room * CGFloat(segment.count) / max(1, total))
                }
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
