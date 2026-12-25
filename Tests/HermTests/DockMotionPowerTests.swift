import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct DockMotionPowerTests {
    @Test func visibleMotionKeepsTickingWithoutSpeedingUpSlowerClocks() {
        let power = DockMotionPower()
        for (lowPower, battery, active, expected) in [
            (false, false, true, 60), (false, false, false, 60),
            (false, true, true, 30), (false, true, false, 15),
            (true, true, true, 20), (true, true, false, 15),
            (true, false, true, 20), (true, false, false, 15),
        ] {
            power.update(lowPower: lowPower, onBattery: battery, active: active)
            #expect(power.conservesPower == (lowPower || battery))
            #expect(power.rate(for: 60) == expected)
            #expect(power.rate(for: 10) == 10)
        }
    }

    @Test func installedLoopsKeepPhaseAndDurationAcrossPowerChanges() throws {
        let power = DockMotionPower()
        let layer = CALayer()
        for key in ["opacity", "position.y"] {
            let loop = CABasicAnimation(keyPath: key)
            loop.duration = 1.6
            loop.timeOffset = 0.4
            loop.repeatCount = .infinity
            power.install(loop, on: layer, key: key)
        }
        let start = try #require(layer.animation(forKey: "opacity")?.beginTime)
        #expect(start > 0)
        for (active, rate) in [(true, 20), (false, 15), (true, 20)] {
            power.update(lowPower: true, onBattery: true, active: active)
            for key in ["opacity", "position.y"] {
                let animation = try #require(layer.animation(forKey: key))
                #expect(animation.preferredFrameRateRange.preferred == Float(rate))
                #expect(animation.duration == 1.6)
                #expect(animation.timeOffset == 0.4)
                #expect(animation.repeatCount == .infinity)
            }
            #expect(layer.animation(forKey: "opacity")?.beginTime == start)
        }
        layer.removeAnimation(forKey: "opacity")
        power.update(lowPower: false, onBattery: false, active: true)
        #expect(layer.animation(forKey: "opacity") == nil)
        #expect(layer.animation(forKey: "position.y")?.preferredFrameRateRange == .default)
    }

    @Test func visibleToolRingKeepsItsLoopAndHiddenHostsStillStop() async throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        func root(visible: Bool) -> some View {
            DockLayerMotion(kind: .botToolRing(avatarSize: 20), color: .blue)
                .environment(\.dockHostVisible, visible)
                .frame(width: 32, height: 32)
        }
        let host = NSHostingView(rootView: root(visible: true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 32, height: 32), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        func findLayerView(_ view: NSView) -> DockLayerMotionView? {
            if let view = view as? DockLayerMotionView { return view }
            return view.subviews.lazy.compactMap { findLayerView($0) }.first
        }

        for visible in [true, false, true] {
            host.rootView = root(visible: visible)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            let view = try #require(findLayerView(host))
            let orbit = try #require(view.layer?.sublayers?.first)
            #expect(orbit.sublayers?.count == 2)
            #expect((orbit.animationKeys()?.isEmpty == false) == visible)
        }
    }
}
