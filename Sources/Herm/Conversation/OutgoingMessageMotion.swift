import SwiftUI

struct OutgoingMessageMotion: ViewModifier {
    let sending: Bool
    @State private var entering = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.offset(y: entering && sending && !reduceMotion ? 12 : 0)
            .onAppear {
                withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18)) { entering = false }
            }
    }
}
