import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SettingsLayoutPreviewTests {
    @Test func previewReturnsWithoutWritingAndApplyOnlyChangesItsOwnPreference() throws {
        let suite = "SettingsLayoutPreview.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // An older saved scale resolves to Compact without rewriting the stored value.
        defaults.set(1.0, forKey: DockWorkspaceScale.preferenceKey)
        let app = NSApplication.shared
        let accessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }

        let host = NSHostingView(
            rootView: VStack {
                DensitySettings()
                ChatViewSettings()
            }.frame(width: 290).defaultAppStorage(defaults))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func elements(_ view: AnyObject) -> [AnyObject] {
            [view] + (view.accessibilityChildren?() ?? []).flatMap { elements($0 as AnyObject) }
        }
        func button(_ label: String) throws -> AnyObject {
            host.layoutSubtreeIfNeeded()
            return try #require(
                elements(host).first { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label })
        }
        func press(_ label: String) throws {
            let target = try button(label)
            #expect(target.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
        }

        try press("Default")
        try press("Tiles")
        #expect(defaults.double(forKey: DockWorkspaceScale.preferenceKey) == 1.0)
        #expect(defaults.object(forKey: ChatViewSettings.gridViewKey) == nil)
        try press("Compact")
        try press("List")
        let unchanged = try button("Apply Compact")
        #expect(unchanged.isAccessibilityEnabled?() == false)
        #expect(defaults.double(forKey: DockWorkspaceScale.preferenceKey) == 1.0)
        #expect(defaults.object(forKey: ChatViewSettings.gridViewKey) == nil)

        try press("Tiles")
        try press("Apply Tiles")
        #expect(defaults.bool(forKey: ChatViewSettings.gridViewKey))
        #expect(defaults.double(forKey: DockWorkspaceScale.preferenceKey) == 1.0)
        try press("Default")
        try press("Apply Default")
        #expect(defaults.double(forKey: DockWorkspaceScale.preferenceKey) == DockWorkspaceScale.defaultTextSize)
        #expect(defaults.bool(forKey: ChatViewSettings.gridViewKey))
    }
}
