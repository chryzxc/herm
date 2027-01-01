import SwiftUI

/// Asks which parts of the front app may go with one spoken request. Every source starts off.
@MainActor
final class VoiceContextConsent: ObservableObject {
    @Published var title = false
    @Published var text = false
    @Published var screenshot = false
    private(set) var includesSources = false

    /// Blocks until answered, because the spoken request waits on the choice.
    func ask(about context: VoiceScreenContext, hasScreenshot: Bool, detail: String) {
        let panel = DockDialogWindow.make(
            DockDialog(
                title: "Share context from \(context.appName)?", fallback: "Cancel", confirmsOnReturn: false,
                close: { NSApp.stopModal() },
                actions: {
                    Button("Include selected sources") { self.includesSources = true }
                    Button("Send speech without screen context", role: .cancel) {}
                },
                message: {
                    VoiceContextSources(consent: self, context: context, hasScreenshot: hasScreenshot, detail: detail)
                }))
        panel.center()
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
    }
}

private struct VoiceContextSources: View {
    @ObservedObject var consent: VoiceContextConsent
    let context: VoiceScreenContext
    let hasScreenshot: Bool
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            Text(detail)
            Text("App name: \(context.appName)")
            if context.windowTitle != nil { Toggle("Window title", isOn: $consent.title) }
            if context.selection != nil || context.visibleText != nil {
                Toggle(
                    context.selection?.isEmpty == false ? "Selected text" : "Visible text", isOn: $consent.text)
            }
            if hasScreenshot { Toggle("Window screenshot", isOn: $consent.screenshot) }
        }
        .toggleStyle(.dockCheckbox)
    }
}
