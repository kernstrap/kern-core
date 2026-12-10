import Foundation

// LOCAL PATCH 222: one countdown for a dated goal. The weeks left and the amount a week still needs were
// worked out in four places with three different ends and three roundings: the sum reading counted to the
// end of the target day and rounded UP ("27 weeks left"), the journey counted to the target instant and
// rounded to the nearest ("26 weeks to go"), and the setup divided by unrounded weeks to the picked date
// ("Needed 64,900/week" where the page said 62,482). Every screen now asks this type, with its `now`.

/// How much time a dated goal has left, and what each remaining week needs. Pure: no clock of its own.
public enum GoalCountdown {

    static let secondsPerWeek: TimeInterval = 7 * 86_400

    /// The moment a goal ends: the end of its target day, so the target day counts in full.
    public static func end(targetDay: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: targetDay)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    /// Weeks from `now` to `end`, unrounded; negative once the end has passed.
    public static func exactWeeks(end: Date, now: Date) -> Double {
        end.timeIntervalSince(now) / secondsPerWeek
    }

    /// The whole weeks a screen shows: rounded to the nearest week, at least one while the goal runs,
    /// 0 once it has ended.
    public static func weeksLeft(end: Date, now: Date) -> Int {
        let exact = exactWeeks(end: end, now: now)
        guard exact > 0 else { return 0 }
        return max(1, Int(exact.rounded()))
    }

    /// What each remaining week has to collect for `remaining` to be reached by `end`: the amount over the
    /// unrounded weeks left, never over less than one week. Nil once nothing remains or the goal has ended.
    /// A recent weekly pace at or above this finishes in time, so the state may be judged against it.
    public static func neededPerWeek(remaining: Double, end: Date, now: Date) -> Double? {
        let exact = exactWeeks(end: end, now: now)
        guard remaining > 0, exact > 0 else { return nil }
        return remaining / max(1, exact)
    }
}
