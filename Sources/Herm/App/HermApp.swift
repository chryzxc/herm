import SwiftUI

@main
enum HermEntry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst().first == "--design" {
            exit(DesignCommand.run(arguments))
        }
        HermApp.main()
    }
}

struct HermApp: App {
    @NSApplicationDelegateAdaptor(HermDelegate.self) private var appDelegate

    var body: some Scene {
        // DockPanelController owns the status item; keep SwiftUI's scene windowless.
        MenuBarExtra(isInserted: .constant(false)) {
            EmptyView()
        } label: {
            EmptyView()
        }
        .commands {
            HermCommandMenus(openSettings: { appDelegate.showSettings() })
        }
    }
}
