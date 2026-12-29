import SwiftUI

struct ContextCapacity: Equatable {
    let fraction: Double
    let remaining: Int
    var percent: Int { Int((fraction * 100).rounded()) }
    var nearLimit: Bool { fraction >= 0.8 }

    init?(used: Int, window: Int) {
        guard used >= 0, window > 0 else { return nil }
        fraction = min(1, Double(used) / Double(window))
        remaining = max(0, window - used)
    }
}

struct ContextCapacityLabel<Symbol: View>: View {
    let capacity: ContextCapacity
    let diameter: CGFloat
    let tint: Color
    let track: Color
    @ViewBuilder let symbol: () -> Symbol
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Circle().stroke(track, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: capacity.fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: capacity.fraction)
                symbol()
            }.frame(width: diameter - 2, height: diameter - 2)
                .frame(width: ComposerControlLabel.hitSize, height: ComposerControlLabel.hitSize).fixedSize()
            ViewThatFits(in: .horizontal) {
                if capacity.nearLimit {
                    Text(capacity.remaining == 0 ? "Full · 100%" : "Near limit · \(capacity.percent)%").fixedSize()
                }
                Text("\(capacity.percent)%").fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }.monospacedDigit().foregroundStyle(tint)
        }
        .help("\(capacity.remaining.formatted()) tokens left in the model window. Show context details.")
        .accessibilityHint("Inspect contributors and compaction settings")
    }
}
