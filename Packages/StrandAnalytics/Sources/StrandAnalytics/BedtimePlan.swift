import Foundation

// BedtimePlan.swift: LOCAL PATCH (not upstream): when to go to bed tonight, and the week's sleep debt.
//
// BEDTIME. With an alarm set, bedtime is the alarm minus the sleep need minus the time it takes to fall
// asleep, so the full need fits before the alarm. With no alarm it is the average bedtime of the
// nights on record. The reminder comes `reminderLeadMinutes` before it.
//
// DEBT. Over the last seven nights that have a record: the sum of (need − slept), a longer night
// paying a shorter one back, never below zero. A night with no record is left out, not counted as a
// night without sleep.
public enum BedtimePlan {

    public static let fallAsleepMinutes = 15
    public static let reminderLeadMinutes = 30
    public static let debtNights = 7

    /// The moment to be in bed for an alarm at `alarm` (Unix seconds).
    public static func bedtime(beforeAlarm alarm: Int, needMinutes: Double) -> Int {
        alarm - Int((needMinutes + Double(fallAsleepMinutes)) * 60)
    }

    public static func debtMinutes(needMinutes: Double, sleptMinutes: [Double]) -> Double {
        max(0, sleptMinutes.suffix(debtNights).reduce(0) { $0 + (needMinutes - $1) })
    }
}
