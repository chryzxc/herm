import Foundation

/// A union of timed event spans, not an estimate of work or a free/busy response.
struct CalendarWorkload: Sendable {
    struct Span: Sendable {
        let interval: DateInterval
        let overlapping: Bool
    }

    struct Window: Sendable {
        let interval: DateInterval
        let spans: [Span]

        var covered: TimeInterval { spans.reduce(0) { $0 + $1.interval.duration } }
        var overlap: TimeInterval { spans.reduce(0) { $0 + ($1.overlapping ? $1.interval.duration : 0) } }

        var longestGap: DateInterval? {
            var longest: DateInterval?
            var cursor = interval.start
            for span in spans {
                if span.interval.start.timeIntervalSince(cursor) > (longest?.duration ?? 0) {
                    longest = DateInterval(start: cursor, end: span.interval.start)
                }
                cursor = span.interval.end
            }
            if interval.end.timeIntervalSince(cursor) > (longest?.duration ?? 0) {
                return DateInterval(start: cursor, end: interval.end)
            }
            return longest
        }

        func includes(_ item: CalendarItem) -> Bool {
            guard !item.isAllDay, item.start < interval.end else { return false }
            if item.isEvent, let end = item.end, end > item.start { return end > interval.start }
            return item.start >= interval.start
        }
    }

    let windows: [Window]
    var covered: TimeInterval { windows.reduce(0) { $0 + $1.covered } }
    var overlap: TimeInterval { windows.reduce(0) { $0 + $1.overlap } }

    init(day: Date, calendar: Calendar, items: [CalendarItem]) {
        guard let bounds = calendar.dateInterval(of: .day, for: day) else {
            windows = []
            return
        }
        // Local boundaries keep noon aligned even on 23- and 25-hour days.
        let boundaries = [6, 12, 18].compactMap {
            calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day)
        }
        let cuts = [bounds.start] + boundaries + [bounds.end]
        windows = zip(cuts, cuts.dropFirst()).compactMap { start, end in
            guard start < end else { return nil }
            var changes: [Date: Int] = [:]
            for item in items where item.isEvent && !item.isAllDay {
                guard let finish = item.end else { continue }
                let lower = max(start, item.start)
                let upper = min(end, finish)
                guard upper > lower else { continue }
                changes[lower, default: 0] += 1
                changes[upper, default: 0] -= 1
            }
            var depth = 0
            var cursor = start
            var spans: [Span] = []
            for time in changes.keys.sorted() {
                if depth > 0 {
                    spans.append(Span(interval: DateInterval(start: cursor, end: time), overlapping: depth > 1))
                }
                depth += changes[time, default: 0]
                cursor = time
            }
            return Window(interval: DateInterval(start: start, end: end), spans: spans)
        }
    }
}
