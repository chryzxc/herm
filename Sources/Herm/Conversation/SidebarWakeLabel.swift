import SwiftUI

struct SidebarWakeLabel: View {
    let title: String
    let owner: String
    let until: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.medium).lineLimit(1)
            Text(owner).foregroundStyle(Color.dockSecondaryText).lineLimit(1).truncationMode(.middle)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Text(SidebarReminderSchedule.label(until))
                    Text("·")
                    Text(until, style: .relative).monospacedDigit()
                }
                Text("In \(until, style: .relative)").monospacedDigit()
            }
            .foregroundStyle(Color.dockSecondaryText)
        }
        .help("\(title)\n\(owner)\n\(SidebarReminderSchedule.label(until))")
        .accessibilityElement(children: .combine)
    }
}
