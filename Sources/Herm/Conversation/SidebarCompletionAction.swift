import SwiftUI

struct SidebarCompletionAction: View {
    let name: String
    @AppStorage private var until: Double

    init(_ settings: GatewayConnectionSettings) {
        name = settings.name
        _until = AppStorage(wrappedValue: 0, GatewayCompletionMute.key(settings.id))
    }

    var body: some View {
        let expiry = Date(timeIntervalSince1970: until)
        TimelineView(.explicit([Date(), expiry].sorted())) { _ in
            if expiry > Date() {
                Button("Unmute \(name) · until \(SidebarReminderSchedule.label(expiry))", icon: .bellRinging) {
                    until = 0
                }
            } else {
                Button("Mute \(name) for one hour", icon: .bellRinging) {
                    until = Date().addingTimeInterval(3600).timeIntervalSince1970
                }
            }
        }
    }
}
