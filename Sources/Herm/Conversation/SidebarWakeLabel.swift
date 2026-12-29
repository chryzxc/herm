import SwiftUI

struct SidebarWakeLabel: View {
    let title: String
    let owner: String
    let until: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.medium).lineLimit(1)
            Text(owner).foregroundStyle(Color.dockSecondaryText).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(SidebarReminderSchedule.label(until))
                Text("·")
                Text(until, style: .relative).monospacedDigit()
            }
            .foregroundStyle(Color.dockSecondaryText)
        }
        .accessibilityElement(children: .combine)
    }
}
