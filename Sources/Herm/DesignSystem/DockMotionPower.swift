import AppKit
import Combine
import IOKit.ps

/// Decorative clocks and render-server loops share one power observer. Keep this
/// independent of host visibility: a background window still needs fresh content.
@MainActor
final class DockMotionPower: ObservableObject {
    static let shared = DockMotionPower()
    @Published private(set) var paused = false
    private var observers: [NSObjectProtocol] = []
    private var source: CFRunLoopSource?

    func update(lowPower: Bool, onBattery: Bool, active: Bool) {
        let next = lowPower || (onBattery && !active)
        if next != paused { paused = next }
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
