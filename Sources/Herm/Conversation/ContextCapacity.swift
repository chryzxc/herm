import SwiftUI

struct ContextCapacity: Equatable {
    let fraction: Double
    var percent: Int { Int((fraction * 100).rounded()) }
    var nearLimit: Bool { fraction >= 0.8 }

    init?(used: Int, window: Int) {
        guard used >= 0, window > 0 else { return nil }
        fraction = min(1, Double(used) / Double(window))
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
        HStack(spacing: 3) {
            ZStack {
                Circle().stroke(track, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: capacity.fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: capacity.fraction)
                symbol()
            }.frame(width: diameter - 2, height: diameter - 2)
            Text(capacity.nearLimit ? "Near limit · \(capacity.percent)%" : "\(capacity.percent)%")
                .monospacedDigit().foregroundStyle(tint)
        }
    }
}
