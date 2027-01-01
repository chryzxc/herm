import SwiftUI

/// Keep the mounted columns in physical order. Other chats stay in recency order within each host,
/// under a heading per period.
struct NavigatorStage<Row: Identifiable, Tile: View>: View {
    let rows: [Row]
    let column: (Row) -> Int?
    let hostID: (Row) -> String
    let host: (Row) -> String
    let date: (Row) -> Date?
    var shares: [CGFloat] = []
    var cursor: Row.ID?
    @ViewBuilder let tile: (Row) -> Tile

    var body: some View {
        let stage = rows.filter { column($0) != nil }
        let history = Dictionary(grouping: rows.filter { column($0) == nil }, by: hostID)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                contents(stage, history: history, width: geometry.size.width)
                    .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
            }
        }
    }

    private func contents(_ stage: [Row], history: [String: [Row]], width: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !stage.isEmpty {
                    heading("Open now")
                    let weights = stage.map { row -> CGFloat in
                        let index = (column(row) ?? 0) - 1
                        return shares.indices.contains(index) ? shares[index] : 1
                    }
                    let widths = NavigatorLayout.thumbnailWidths(weights, width: width)
                    let columns = widths.dropLast().map { GridItem(.fixed($0), spacing: 8) } + [GridItem(.flexible())]
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(stage) { row in tile(row).id(row.id) }
                    }
                }
                let hosts = history.keys.sorted()
                let now = Date()
                ForEach(hosts, id: \.self) { id in
                    let group = history[id] ?? []
                    let name = group.first.map(host) ?? id
                    ForEach(NavigatorPeriod.sections(group, date: date, now: now), id: \.period) { section in
                        heading(hosts.count > 1 ? "\(name), \(section.period.title)" : section.period.title)
                        ForEach(section.rows) { row in tile(row).id(row.id) }
                    }
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockSecondaryText)
            .dockPadding(.horizontal, DockSpacing.group).dockPadding(.top, 14).dockPadding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

enum NavigatorPeriod: Int, CaseIterable {
    case today, yesterday, week, older

    var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .week: "Last 7 days"
        case .older: "Older"
        }
    }

    init(_ date: Date?, now: Date, calendar: Calendar = .current) {
        let days = date.flatMap {
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: $0), to: calendar.startOfDay(for: now)
            ).day
        }
        switch days {
        case .some(...0): self = .today
        case .some(1): self = .yesterday
        case .some(2...7): self = .week
        default: self = .older
        }
    }

    /// Rows keep their incoming order inside each period, and empty periods are dropped.
    static func sections<Row>(
        _ rows: [Row], date: (Row) -> Date?, now: Date, calendar: Calendar = .current
    ) -> [(period: NavigatorPeriod, rows: [Row])] {
        let groups = Dictionary(grouping: rows) { NavigatorPeriod(date($0), now: now, calendar: calendar) }
        return allCases.compactMap { period in groups[period].map { (period, $0) } }
    }
}
