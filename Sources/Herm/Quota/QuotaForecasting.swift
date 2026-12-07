import Foundation

/// Pace forecasts derived from a provider quota window. All estimates compare
/// the reported balance against an even-consumption baseline; providers do not
/// report actual consumption-rate data.
enum QuotaForecasting {
    /// Estimates when the current consumption pace would exhaust a window.
    /// Intentionally nil when the forecast lands after the real reset or when
    /// there is not enough elapsed cycle time to derive a pace.
    static func limitForecast(for window: ProviderQuotaWindow, now: Date = .now) -> Date? {
        guard let remaining = window.remainingPercent,
            let reset = window.resetsAt,
            remaining > 0, remaining < 100,
            reset > now
        else { return nil }
        guard let duration = cycleDuration(for: window, now: now) ?? (isRollingLabel(window.label) ? 5 * 3_600 : nil)
        else { return nil }
        let elapsed = duration - reset.timeIntervalSince(now)
        guard elapsed > 10 * 60 else { return nil }
        let forecast = now.addingTimeInterval((remaining / (100 - remaining)) * elapsed)
        return forecast < reset ? forecast : nil
    }

    /// Balance relative to the even-use budget through today, in percentage
    /// points of the full window. Unused budget carries forward; a negative
    /// balance is how far today's budget has been exceeded.
    static func dailyBudgetBalance(for window: ProviderQuotaWindow, now: Date = .now) -> Double? {
        guard let remaining = window.remainingPercent,
            let marker = visibleDailyBudgetMarker(for: window, now: now)
        else { return nil }

        return remaining - marker
    }

    /// Remaining balance that should be left after spending the cumulative
    /// budget available through the end of today. This is the yellow marker
    /// shown on the quota meter.
    static func dailyBudgetMarker(for window: ProviderQuotaWindow, now: Date = .now) -> Double? {
        guard let reset = window.resetsAt,
            reset > now,
            let duration = cycleDuration(for: window, now: now)
        else { return nil }

        let daysInCycle = max(1, Int(duration / 86_400))
        let elapsed = max(0, duration - reset.timeIntervalSince(now))
        let currentDay = min(daysInCycle, max(1, Int(floor(elapsed / 86_400)) + 1))
        let spentByEndOfToday = Double(currentDay) / Double(daysInCycle) * 100
        return max(0, min(100, 100 - spentByEndOfToday))
    }

    /// The daily-budget marker to draw on a meter, or nil when the window has
    /// no daily budget to show (short rolling windows, or nothing left).
    static func visibleDailyBudgetMarker(for window: ProviderQuotaWindow, now: Date = .now) -> Double? {
        guard let remaining = window.remainingPercent, remaining > 0 else { return nil }
        return dailyBudgetMarker(for: window, now: now)
    }

    /// Expected remaining percentage if the window's allowance were consumed
    /// evenly throughout its cycle. Deliberately separate from the daily
    /// allowance: the marker compares actual balance to the pace line (for
    /// example, ~71% expected after two days of a seven-day window).
    static func expectedRemainingMarker(for window: ProviderQuotaWindow, now: Date = .now) -> Double? {
        guard let reset = window.resetsAt, reset > now, reset.timeIntervalSince(now) > 24 * 60 * 60 else { return nil }
        guard let duration = cycleDuration(for: window, now: now) else { return nil }
        let elapsed = min(max(0, duration - reset.timeIntervalSince(now)), duration)
        return max(0, min(100, 100 * (1 - elapsed / duration)))
    }

    /// Multi-day cycle length: from a weekly or monthly label, or, for a window a provider
    /// calls "Session" or "Rolling" that resets more than a day out (Codex's account-wide
    /// allowance), from the time left until its reset. Nil for short rolling windows and
    /// unrecognized labels.
    static func cycleDuration(for window: ProviderQuotaWindow, now: Date = .now) -> TimeInterval? {
        let label = window.label.lowercased()
        if label.contains("week") { return 7 * 86_400 }
        if label.contains("month") { return 30 * 86_400 }
        guard isRollingLabel(label), let reset = window.resetsAt else { return nil }
        let left = reset.timeIntervalSince(now)
        guard left > 86_400 else { return nil }
        if left <= 7 * 86_400 { return 7 * 86_400 }
        if left <= 30 * 86_400 { return 30 * 86_400 }
        return nil
    }

    private static func isRollingLabel(_ label: String) -> Bool {
        let label = label.lowercased()
        return label.contains("session") || label.contains("rolling")
    }
}
