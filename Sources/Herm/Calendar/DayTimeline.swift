import SwiftUI

struct DayTimelineEntry: Identifiable {
    enum Kind: String {
        case scheduled = "Scheduled"
        case projected = "Projected"
        case actual = "Actual"
        case decision = "Decision"
    }
    let id: String
    let date: Date
    var end: Date? = nil
    let kind: Kind
    let title: String
    var open: (@MainActor () -> Void)? = nil

    static func conflicts(_ entries: [Self]) -> Set<String> {
        let schedule = entries.filter { $0.kind == .scheduled || $0.kind == .projected }.sorted { $0.date < $1.date }
        var result = Set<String>()
        var previous: Self?
        var longest: Self?
        for item in schedule {
            if let previous, previous.date == item.date { result.formUnion([previous.id, item.id]) }
            if let longest, let end = longest.end, item.date < end { result.formUnion([longest.id, item.id]) }
            if let end = item.end, end > (longest?.end ?? .distantPast) { longest = item }
            previous = item
        }
        return result
    }
}

struct DayTimeline: View {
    let entries: [DayTimelineEntry]
    let accent: Color
    let warning: Color

    var body: some View {
        let overlaps = DayTimelineEntry.conflicts(entries)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(entries.sorted { $0.date < $1.date }) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.date, style: .time).monospacedDigit().frame(width: 72, alignment: .trailing)
                    Image(
                        systemName: item.kind == .actual ? "circle.fill" : item.kind == .decision ? "diamond" : "circle"
                    )
                    .foregroundStyle(item.kind == .decision ? warning : accent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.kind.rawValue + (overlaps.contains(item.id) ? " · Overlap" : ""))
                            .fontWeight(.semibold).foregroundStyle(overlaps.contains(item.id) ? warning : accent)
                        if let open = item.open {
                            Button(action: open) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(item.title).multilineTextAlignment(.leading)
                                    DockIcon(.caretRight, size: 10, color: .dockSecondaryText)
                                        .accessibilityHidden(true)
                                }
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityHint("Open source")
                        } else {
                            Text(item.title)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
