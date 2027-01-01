import SwiftUI

enum DesktopCaptureShortcut {
    static let key = "herm.shortcut.window-capture"
    static var stored: QuickCaptureChord {
        UserDefaults.standard.string(forKey: key).flatMap(QuickCaptureChord.init(rawValue:)) ?? .off
    }
}

struct DesktopCaptureSettings: View {
    @AppStorage("herm.capture.includeAppText") private var includeText = false
    @AppStorage("herm.capture.app") private var app = false
    @AppStorage("herm.capture.title") private var title = false
    var body: some View {
        SettingsPreferenceRow(title: "App name", detail: "Attach to window captures.") {
            SettingsPreferenceSwitch(isOn: $app)
        }
        SettingsPreferenceRow(title: "Window title", detail: "Attach to window captures.") {
            SettingsPreferenceSwitch(isOn: $title)
        }
        SettingsPreferenceRow(
            title: "Include app text",
            detail: "Include accessible text with window captures. Requires Accessibility access."
        ) {
            SettingsPreferenceSwitch(isOn: $includeText)
        }
        .onChange(of: includeText) { _, enabled in
            if enabled { _ = DesktopCaptureService.requestAppTextPermission() }
        }
    }
}
