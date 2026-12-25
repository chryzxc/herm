import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct DockMotionPowerTests {
    @Test func lowPowerAlwaysPausesAndBatteryPausesOnlyInBackground() {
        let power = DockMotionPower()
        for active in [false, true] {
            for battery in [false, true] {
                power.update(lowPower: true, onBattery: battery, active: active)
                #expect(power.paused)
                power.update(lowPower: false, onBattery: battery, active: active)
                #expect(power.paused == (battery && !active))
            }
        }
    }

    @Test func backgroundBatteryStopsAndRestartsAnInstalledLayerLoop() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let power = DockMotionPower()
        let root = DockLayerMotion(kind: .botToolRing(avatarSize: 20), color: .blue, power: power)
        let host = NSHostingView(rootView: root.frame(width: 32, height: 32))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 32, height: 32), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        func findLayerView(_ view: NSView) -> DockLayerMotionView? {
            if let view = view as? DockLayerMotionView { return view }
            return view.subviews.lazy.compactMap { findLayerView($0) }.first
        }

        for active in [true, false, true] {
            power.update(lowPower: false, onBattery: true, active: active)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            let view = try #require(findLayerView(host))
            let orbit = try #require(view.layer?.sublayers?.first)
            #expect(orbit.sublayers?.count == 2)
            #expect((orbit.animationKeys()?.isEmpty == false) == active)
        }
    }
}
