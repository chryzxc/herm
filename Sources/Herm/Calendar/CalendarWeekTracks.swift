import SwiftUI

struct CalendarWeekTracks: View {
    let projection: CalendarAgenda.Projection
    let selected: Date
    let windowStart: Date?
    let eventNotice: String?
    let select: (Date, Date?) -> Void

    private var calendar: Calendar { projection.request.inputs.calendar }
    private var filtered: Bool { projection.request.filter != .all || !projection.request.query.isEmpty }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 520
            let labelWidth: CGFloat = compact ? 76 : 150
            let totalWidth: CGFloat = compact ? 74 : 84
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Text(filtered ? "Matches" : "Day").frame(width: labelWidth, alignment: .leading)
                    ForEach(["00", "06", "12", "18"], id: \.self) { hour in
                        Text(hour).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Events").frame(width: totalWidth, alignment: .trailing)
                }
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(Color.dockSecondaryText)
                .frame(height: 28)
                ForEach(projection.workload.keys.sorted(), id: \.self) { day in
                    if let load = projection.workload[day] {
                        let items = projection.visible[day] ?? []
                        HStack(spacing: 0) {
                            dayButton(day, items: items, compact: compact).frame(width: labelWidth)
                            ForEach(load.windows, id: \.interval.start) { window in
                                band(day, window: window, items: items.filter(window.includes))
                            }
                            totals(load).frame(width: totalWidth, alignment: .trailing)
                        }
                        .frame(maxHeight: .infinity)
                        .background {
                            if selected == day {
                                Color.dockAccentMuted
                            } else if calendar.isDateInWeekend(day) {
                                Color.dockSurface2
                            }
                        }
                        .overlay(alignment: .top) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
                    }
                }
                HStack(spacing: 12) {
                    Label("Event", systemImage: "rectangle.fill").foregroundStyle(DockCategoryTone.event.color)
                    Label("Overlap", systemImage: "rectangle.split.1x2.fill").foregroundStyle(Color.dockWarning)
                    Label("Reminder", systemImage: "circle.fill").foregroundStyle(DockCategoryTone.reminder.color)
                    Label("Run", systemImage: "square.fill").foregroundStyle(DockCategoryTone.automation.color)
                }
                .dockFont(.metadata)
                .dockPadding(.top, 12)
                let hint =
                    filtered
                    ? "Bars include all enabled calendars. Filters apply to counts, points and the inspector."
                    : "Select a time range to inspect it, or a date for the whole day."
                Text(eventNotice ?? hint)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .dockPadding(.top, 6)
            }
            .frame(height: proxy.size.height)
        }
    }

    private func dayButton(_ day: Date, items: [CalendarItem], compact: Bool) -> some View {
        let active = day == selected
        return Button {
            select(day, nil)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day()))
                        .dockFont(.body, weight: active ? .semibold : .regular)
                        .foregroundStyle(Color.dockPrimaryText)
                    if calendar.isDateInToday(day) {
                        Circle().fill(Color.dockAccent).frame(width: 6, height: 6)
                    }
                }
                Text("\(items.count) \(items.count == 1 ? "item" : "items")")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                if !compact, let first = items.first {
                    Text(first.title).dockFont(.metadata).foregroundStyle(Color.dockMetadataText).lineLimit(1)
                }
            }
            .dockPadding(.horizontal, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), whole day, \(items.count) items")
        .accessibilityAddTraits(active && windowStart == nil ? .isSelected : [])
    }

    private func totals(_ load: CalendarWorkload) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(eventNotice == nil ? Self.duration(load.covered) : "—")
                .dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
            if eventNotice == nil, load.overlap > 0 {
                Label(Self.duration(load.overlap), systemImage: "rectangle.split.1x2.fill")
                    .dockFont(.metadata).foregroundStyle(Color.dockWarning)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            eventNotice ?? "\(Self.duration(load.covered)) of events, \(Self.duration(load.overlap)) overlapping")
    }

    private func band(_ day: Date, window: CalendarWorkload.Window, items: [CalendarItem]) -> some View {
        let interval = window.interval
        let active = interval.start == windowStart
        let summary =
            eventNotice ?? "\(Self.duration(window.covered)) of events, \(Self.duration(window.overlap)) overlapping"
        let label =
            "\(day.formatted(.dateTime.weekday(.wide).day())), \(Self.times(interval)), \(summary), \(items.count) items"
        return Button {
            select(day, active ? nil : interval.start)
        } label: {
            Canvas { context, size in
                let scale = size.width / interval.duration
                let mid = size.height / 2
                let hours = interval.duration / 3600
                for tick in 0..<Int(hours.rounded(.up)) {
                    let x = CGFloat(tick) * size.width / hours
                    let rect = CGRect(x: x, y: 0, width: 1, height: size.height)
                    context.fill(Path(rect), with: .color(Color.dockBorderLight.opacity(tick == 0 ? 1 : 0.35)))
                }
                if eventNotice == nil {
                    for span in window.spans {
                        let x = span.interval.start.timeIntervalSince(interval.start) * scale
                        let width = max(1, span.interval.duration * scale)
                        if span.overlapping {
                            for offset in [-11.0, 1.0] {
                                let rect = CGRect(x: x, y: mid + offset, width: width, height: 10)
                                context.fill(Path(rect), with: .color(.dockWarning))
                            }
                        } else {
                            let rect = CGRect(x: x, y: mid - 7, width: width, height: 14)
                            context.fill(Path(rect), with: .color(DockCategoryTone.event.fill))
                        }
                    }
                }
                for item in items {
                    let x = min(size.width - 8, max(0, item.start.timeIntervalSince(interval.start) * scale - 4))
                    switch item.kind {
                    case .reminder:
                        let rect = CGRect(x: x, y: mid - 21, width: 8, height: 8)
                        context.fill(Path(ellipseIn: rect), with: .color(DockCategoryTone.reminder.fill))
                    case .automation:
                        let rect = CGRect(x: x, y: mid + 13, width: 8, height: 8)
                        context.fill(Path(rect), with: .color(DockCategoryTone.automation.fill))
                    default: break
                    }
                }
            }
            .background(active ? Color.dockAccentMuted : Color.clear)
            .overlay {
                if active {
                    Rectangle().strokeBorder(Color.dockAccent, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }

    static func times(_ interval: DateInterval) -> String {
        let format = Date.FormatStyle.dateTime.hour().minute()
        return "\(interval.start.formatted(format))–\(interval.end.formatted(format))"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds > 0 && seconds < 60 { return "<1m" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }
}
