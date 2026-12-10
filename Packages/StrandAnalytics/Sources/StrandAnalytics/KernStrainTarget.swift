import Foundation

// LOCAL PATCH (not upstream): the day's Strain target from the wearer's own weeks, and ways to reach it.
//
// `KernChargePlan.effortTargetStored` gives everyone the same band for a Charge. The personal target keeps
// Charge deciding how big a day it should be, but reads the size off the wearer's own last four weeks: a low
// Charge asks for one of their easier days, a high Charge for one of their bigger ones. Their own weeks can
// be quiet (an injury, a desk month), and a target copied from a quiet month only asks for more quiet, so the
// personal band stays at most `maxBelowFormula` under the formula's and `maxAboveFormula` over it. The limits
// come from PMData: at 15 below, a day on target no longer cost next-morning readiness (+0.01, against −0.23
// at 10 and −0.53 for the formula), while a quiet month still cannot pull the target all the way down. It is
// opt-in and experimental.
//
// The ways to get there replay the wearer's own recent workouts on top of today's Strain. A day's Strain is
// a log curve over an additive load (`StrainScorer.effortValue(load:)`), so a workout's minutes add load,
// not points: the same walk adds fewer points to a big day than to a quiet one. Each suggestion is solved
// on the load axis and turned back into points, from the load per minute that workout actually showed.
//
// Presentation only: nothing here is stored. Analysis migration required: no.
public enum KernStrainTarget {

    /// How the day's target is set.
    public enum Mode: String, CaseIterable, Sendable {
        /// `KernChargePlan`: the same band for everyone at a Charge.
        case formula
        /// From the wearer's own last `windowDays` (experimental).
        case personal
    }

    /// Days of history the personal band reads.
    public static let windowDays = 28
    /// Days with a Strain inside the window before a personal band is offered.
    public static let minimumDays = 14
    /// The personal band's middle stays at most this many points (0–100 axis) under the formula's middle…
    public static let maxBelowFormula = 15.0
    /// …and at most this many over it.
    public static let maxAboveFormula = 20.0
    /// A typical (median) day below this counts as a quiet month, which the screens say.
    public static let quietTypical = 35.0
    /// Charge 0 asks for this percentile of the wearer's days, Charge 100 for `highPercentile`.
    public static let lowPercentile = 0.20
    public static let highPercentile = 0.90
    /// Half the band's width is half the wearer's interquartile range, kept between these (0–100 axis).
    /// The upper end is the formula's own half width.
    public static let minHalfWidth = 5.0
    public static var maxHalfWidth: Double { KernChargePlan.halfWidth21 * 100 / 21 }
    /// Days with a Strain before "what worked for you" could say anything (not built yet; shown as progress).
    public static let whatWorkedDays = 56

    /// A personal band and what it was read from.
    public struct Personal: Equatable, Sendable {
        /// The band on the 0–100 axis.
        public let band: ClosedRange<Double>
        /// The formula's band for the same Charge.
        public let formula: ClosedRange<Double>
        /// The wearer's median day in the window.
        public let typical: Double
        /// The wearer's 75th-percentile day (where "bigger days" start).
        public let bigDays: Double
        /// The percentile of the wearer's days this Charge asked for (0–1).
        public let percentile: Double
        /// The band's middle as read from the wearer's days, before the formula limit.
        public let unlimitedMiddle: Double
        /// Days with a Strain the band was read from.
        public let days: Int

        /// How far the band's middle sits from the formula's (negative = lower).
        public var fromFormula: Double { middle(band) - middle(formula) }
        /// Whether the formula limit moved the band.
        public var limited: Bool { abs(unlimitedMiddle - middle(band)) > 0.05 }
        /// Whether the window was a quiet one.
        public var quiet: Bool { typical < KernStrainTarget.quietTypical }
    }

    /// The band to use today, and the personal reading when the mode asked for one and there was enough.
    public struct Target: Equatable, Sendable {
        public let band: ClosedRange<Double>
        public let mode: Mode
        public let personal: Personal?
        /// True when the personal mode was asked for but there were too few days, so the formula stands.
        public var fellBack: Bool { mode == .personal && personal == nil }
    }

    /// The day's target. `history` is the wearer's stored day Strain (0–100) over the last `windowDays`
    /// complete days, today excluded; days without a Strain are left out by the caller.
    public static func target(mode: Mode, charge: Double?, history: [Double]) -> Target? {
        guard let formula = KernChargePlan.effortTargetStored(charge: charge) else { return nil }
        let p = mode == .personal ? personal(charge: charge, history: history) : nil
        return Target(band: p?.band ?? formula, mode: mode, personal: p)
    }

    /// The personal band, or nil without a Charge or with fewer than `minimumDays` days.
    public static func personal(charge: Double?, history: [Double]) -> Personal? {
        guard let charge, charge.isFinite, let formula = KernChargePlan.effortTargetStored(charge: charge)
        else { return nil }
        let days = history.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard days.count >= minimumDays else { return nil }
        let c = min(100, max(0, charge)) / 100
        let percentile = lowPercentile + (highPercentile - lowPercentile) * c
        let raw = quantile(days, percentile)
        let formulaMiddle = middle(formula)
        let mid = min(formulaMiddle + maxAboveFormula, max(formulaMiddle - maxBelowFormula, raw))
        let iqr = quantile(days, 0.75) - quantile(days, 0.25)
        let half = min(maxHalfWidth, max(minHalfWidth, iqr / 2))
        let top = StrainScorer.maxStrain - 0.01
        let band = max(0, min(top, mid - half))...min(top, max(0, mid + half))
        return Personal(band: band, formula: formula, typical: quantile(days, 0.5),
                        bigDays: quantile(days, 0.75), percentile: percentile, unlimitedMiddle: raw,
                        days: days.count)
    }

    // MARK: - Ways to get there

    /// One of the wearer's recent workouts, as the suggestions read it.
    public struct Activity: Equatable, Sendable {
        public let sport: String
        public let start: Date
        public let minutes: Double
        /// The workout's own Strain on the 0–100 axis (scored alone, as the workout page shows it).
        public let effort: Double
        public let steps: Int?

        public init(sport: String, start: Date, minutes: Double, effort: Double, steps: Int?) {
            self.sport = sport
            self.start = start
            self.minutes = minutes
            self.effort = effort
            self.steps = steps
        }

        /// Load per minute this workout showed.
        public var loadPerMinute: Double {
            minutes > 0 ? StrainScorer.effortLoad(forEffortValue: effort) / minutes : 0
        }
        var isWalk: Bool { sport.localizedCaseInsensitiveContains("walk") || sport.localizedCaseInsensitiveContains("hik") }
    }

    /// A suggestion: this many minutes of an activity like `like`.
    public struct Way: Equatable, Sendable {
        public let like: Activity
        public let minutes: Int
        /// Steps at that workout's own step rate, for walks that counted steps.
        public let steps: Int?
        /// Points it adds to today's Strain.
        public let adds: Double
    }

    /// Suggestions are left out above this many minutes, or above `maxStretch` times the workout's own length.
    public static let maxMinutes = 120.0
    public static let maxStretch = 2.5
    /// Workouts this low on their own say too little about a minute's worth.
    public static let minActivityEffort = 3.0

    /// Up to `limit` ways to lift `current` (0–100) to `targetLow`, one per sport, the most recent workout
    /// of each, walks first, then the shortest. Empty when the target is already reached.
    public static func ways(current: Double, targetLow: Double, recent: [Activity], limit: Int = 3) -> [Way] {
        guard targetLow > current else { return [] }
        let have = StrainScorer.effortLoad(forEffortValue: max(0, current))
        let need = StrainScorer.effortLoad(forEffortValue: targetLow) - have
        guard need > 0 else { return [] }
        var seen = Set<String>()
        var out: [Way] = []
        for a in recent.sorted(by: { $0.start > $1.start }) {
            let sport = a.sport.lowercased()
            guard !seen.contains(sport), a.minutes >= 5, a.effort >= minActivityEffort else { continue }
            let perMinute = a.loadPerMinute
            guard perMinute > 0 else { continue }
            let minutes = (need / perMinute).rounded(.up)
            guard minutes <= maxMinutes, minutes <= a.minutes * maxStretch else { continue }
            seen.insert(sport)
            let adds = StrainScorer.effortValue(load: have + perMinute * minutes) - current
            let steps = a.steps.flatMap { s -> Int? in
                guard s > 0, a.isWalk else { return nil }
                return Int((Double(s) / a.minutes * minutes / 100).rounded() * 100)
            }
            out.append(Way(like: a, minutes: Int(minutes), steps: steps, adds: adds))
        }
        return Array(out.sorted {
            if $0.like.isWalk != $1.like.isWalk { return $0.like.isWalk }
            return $0.minutes < $1.minutes
        }.prefix(limit))
    }

    // MARK: - Helpers

    static func middle(_ r: ClosedRange<Double>) -> Double { (r.lowerBound + r.upperBound) / 2 }

    /// Linear-interpolated quantile of an ascending array (`q` in 0...1).
    static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard let first = sorted.first else { return 0 }
        guard sorted.count > 1 else { return first }
        let pos = min(1, max(0, q)) * Double(sorted.count - 1)
        let i = Int(pos.rounded(.down)), f = pos - Double(i)
        return i + 1 < sorted.count ? sorted[i] + (sorted[i + 1] - sorted[i]) * f : sorted[i]
    }
}

private func middle(_ r: ClosedRange<Double>) -> Double { KernStrainTarget.middle(r) }
