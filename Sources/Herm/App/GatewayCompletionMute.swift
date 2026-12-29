import Foundation

enum GatewayCompletionMute {
    static func key(_ gateway: String) -> String { "herm.notifications.completions.until.\(gateway)" }

    static func active(gateway: String, defaults: UserDefaults, now: Date) -> Bool {
        defaults.double(forKey: key(gateway)) > now.timeIntervalSince1970
    }
}
