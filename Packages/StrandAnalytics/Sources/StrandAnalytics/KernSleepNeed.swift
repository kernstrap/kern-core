import Foundation

// LOCAL PATCH (not upstream): one night's sleep need, moved by what came before it.
//
// The stored `sleep_need_min` is the usual need (`AnalyticsEngine.Rest.personalizedNeedHours`: the upper
// quartile of recent nights, never under the 8 h adult target). It stays the same from night to night, so the
// Sleep page named 8 h every day whatever the wearer had done. This adds three parts on top of it, the way
// WHOOP's own sleep need moves:
//
//   need = usual + debt + effort − naps
//
// - debt: `SleepDebt.ledger` over the nights before, measured against the usual need (so the debt never feeds
//   its own target). 55 % of what was missed carries forward, as upstream's debt card already counts it.
//   Capped at `maxDebtMin`, so one bad week cannot ask for twelve hours.
// - effort: the day before the night, on the 0 to 100 Effort scale. Nothing up to `effortFloor` (an ordinary
//   day), then rising in a straight line to `maxEffortMin` at 100.
// - naps: asleep minutes in the naps of the day before the night, taken off minute for minute.
//
// The total is held between `minTotalMin` and `maxTotalMin`. Presentation only: no stored value or score
// reads it (the stored Rest score keeps the usual need), so it needs no analysis migration.
public enum KernSleepNeed {

    public static let effortFloor: Double = 33
    public static let maxEffortMin: Double = 45
    public static let maxDebtMin: Double = 90
    public static let minTotalMin: Double = 240
    public static let maxTotalMin: Double = 660

    public struct Breakdown: Equatable, Sendable {
        public let usualMin: Double
        public let debtMin: Double
        public let effortMin: Double
        public let napMin: Double
        public let totalMin: Double
    }

    /// Extra minutes for a day's Effort (0 to 100), nil or under the floor gives none.
    public static func effortMinutes(_ effort: Double?) -> Double {
        guard let effort, effort.isFinite, effort > effortFloor else { return 0 }
        let share = min(1, (effort - effortFloor) / (100 - effortFloor))
        return round1(share * maxEffortMin)
    }

    /// The need for one night.
    /// - Parameters:
    ///   - usualMin: the stored usual need for that night, in minutes.
    ///   - nightsBefore: the nights before it, oldest first, in minutes asleep (naps already credited, see
    ///     `SleepDebt.creditedSleepMin`). A nil or zero night is skipped, never read as no sleep.
    ///   - effortBefore: Effort (0 to 100) of the day that ends with this night.
    ///   - napMinBefore: minutes asleep in that day's naps.
    public static func breakdown(usualMin: Double, nightsBefore: [(day: String, sleptMin: Double?)],
                                 effortBefore: Double?, napMinBefore: Double) -> Breakdown {
        let usual = max(usualMin, 0)
        let ledger = SleepDebt.ledger(series: nightsBefore.map { (day: $0.day, totalSleepMin: $0.sleptMin) },
                                      needHours: usual / 60)
        let debt = min(ledger.magnitudeMin, maxDebtMin)
        let effort = effortMinutes(effortBefore)
        let naps = max(napMinBefore.isFinite ? napMinBefore : 0, 0)
        let total = min(max(usual + debt + effort - naps, minTotalMin), maxTotalMin)
        return Breakdown(usualMin: usual, debtMin: debt, effortMin: effort, napMin: naps, totalMin: round1(total))
    }

    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}
