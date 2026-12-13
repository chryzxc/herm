import SwiftUI

/// Each mounted anchor owns only its dwell state. Starting or cancelling a hover
/// never invalidates the waterfall, and the preview is created only after dwell.
struct SessionTraceHover<Preview: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let preview: () -> Preview
    @State private var overAnchor = false
    @State private var overPreview = false
    @State private var showing = false
    @State private var keyboardPreview = false
    @State private var dwell: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { overAnchor = $0 }
            .accessibilityAction(named: Text("Preview step")) {
                guard enabled else { return }
                keyboardPreview = true
                showing = true
            }
            .dockPopover(isPresented: $showing, arrowEdge: .trailing) {
                preview()
                    .onHover { overPreview = $0 }
                    .onExitCommand { showing = false }
            }
            .onChange(of: overAnchor || overPreview) { _, hovering in
                dwell?.cancel()
                guard enabled, hovering ? !showing : (showing && !keyboardPreview) else { return }
                dwell = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(hovering ? 260 : 150)) } catch { return }
                    guard !Task.isCancelled else { return }
                    showing = hovering
                }
            }
            .onChange(of: showing) { _, visible in
                if !visible {
                    overPreview = false
                    keyboardPreview = false
                }
            }
            .onChange(of: enabled) { _, value in
                if !value {
                    dwell?.cancel()
                    showing = false
                }
            }
            .onDisappear { dwell?.cancel() }
    }
}
