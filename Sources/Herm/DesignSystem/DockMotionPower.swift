import AppKit
import Combine
import IOKit.ps

/// Decorative clocks and render-server loops share one power observer. Keep this
/// independent of host visibility: a background window still needs fresh content.
@MainActor
final class DockMotionPower: ObservableObject {
    static let shared = DockMotionPower()
    @Published private(set) var frameLimit: Int?
    private(set) var conservesPower = false
    private let loops = NSMapTable<CALayer, NSMutableSet>.weakToStrongObjects()
    private var observers: [NSObjectProtocol] = []
    private var source: CFRunLoopSource?

    func update(lowPower: Bool, onBattery: Bool, active: Bool) {
        conservesPower = lowPower || onBattery
        let next: Int?
        if !lowPower && !onBattery {
            next = nil
        } else if !active {
            next = 15
        } else {
            next = lowPower ? 20 : 30
        }
        guard next != frameLimit else { return }
        frameLimit = next
        // Core Animation copies animations on installation. Reapply only our live loops,
        // preserving their original local start times, durations and phase offsets.
        for case let layer as CALayer in loops.keyEnumerator() {
            guard let keys = loops.object(forKey: layer) else { continue }
            for case let key as String in keys {
                guard let current = layer.animation(forKey: key), current.repeatCount == .infinity,
                    let copy = current.copy() as? CAAnimation
                else { continue }
                copy.preferredFrameRateRange = frameRange
                layer.add(copy, forKey: key)
            }
        }
    }

    func rate(for requested: Int) -> Int {
        min(requested, frameLimit ?? requested)
    }

    private var frameRange: CAFrameRateRange {
        guard let frameLimit else { return .default }
        let fps = Float(frameLimit)
        return CAFrameRateRange(minimum: min(15, fps), maximum: fps, preferred: fps)
    }

    func install(_ animation: CAAnimation, on layer: CALayer, key: String) {
        let keys = loops.object(forKey: layer) ?? NSMutableSet()
        keys.add(key)
        loops.setObject(keys, forKey: layer)
        animation.preferredFrameRateRange = frameRange
        if animation.beginTime == 0 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        }
        layer.add(animation, forKey: key)
    }

    static func start() {
        guard shared.observers.isEmpty else { return }
        for name in [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
        ] {
            shared.observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { shared.refresh() }
                })
        }
        // The power source can change without a change in Low Power Mode.
        if let source = IOPSNotificationCreateRunLoopSource(
            { _ in
                MainActor.assumeIsolated { DockMotionPower.shared.refresh() }
            }, nil)?.takeRetainedValue()
        {
            shared.source = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        shared.refresh()
    }

    private func refresh() {
        let onBattery =
            IOPSCopyPowerSourcesInfo().map { info in
                IOPSGetProvidingPowerSourceType(info.takeRetainedValue()).takeUnretainedValue() as String
                    == kIOPSBatteryPowerValue
            } ?? false
        update(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, onBattery: onBattery, active: NSApp.isActive)
    }
}
