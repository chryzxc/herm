import SwiftUI

struct HermBrowserSettings: View {
    @AppStorage(AgentBrowser.openInHermKey) private var enabled = true

    var body: some View {
        SettingsPreferenceRow(
            title: "Use Herm's browser",
            detail:
                "Show web pages in the chat’s Browser tab. Turn this off to open web links in your default browser. Local HTML previews always open in the chat."
        ) {
            SettingsPreferenceSwitch(isOn: $enabled)
        }
    }
}
