import Foundation

// LOCAL PATCH 130 (not upstream): resting energy that moves a little with the body, day to day.
//
// The basal half of a day's energy was the profile BMR (weight, height, age) scaled to the Apple Watch
// level, so every full day read the same figure (1924 kcal for the owner). A real resting burn moves a
// few percent: a higher resting heart rate and a warmer body both go with a higher metabolic rate (core
// temperature raises it roughly 7–13 % per °C). This nudges each day's BMR by the strap's own two
// signals, each against the wearer's own normal, and clamps the total so it can never become the story:
//
//   fraction = 0.008 × (resting HR − own median of the 28 nights before, bpm)
//            + 0.04  × (skin temperature deviation from own normal, °C)
//   clamped to ±6 %.
//
// The skin term is a conservative third of the core-temperature effect, because the wrist runs far
// below the core and swings with the room. Both terms are centred on the wearer's own normal, so over
// time the mean adjustment is close to zero and the long-run level stays where the watch calibration
// put it. A day missing a signal leaves that term out; a day missing both keeps the plain BMR.
public enum KernRestingAdjustment {
    /// Fraction of BMR per bpm of resting heart rate above the wearer's own median.
    public static let perBpm = 0.008
    /// Fraction of BMR per °C of skin temperature above the wearer's own normal.
    public static let perDegree = 0.04
    /// The adjustment never moves the day more than this, either way.
    public static let limit = 0.06
    /// Nights of the wearer's own resting heart rate before the median is trusted.
    public static let minBaselineNights = 5
    /// How many earlier nights the median looks back over.
    public static let baselineNights = 28

    /// The median of the most recent `baselineNights` values, or nil below `minBaselineNights`.
    public static func baseline(prior: [Double]) -> Double? {
        let recent = prior.filter { $0.isFinite && $0 > 20 && $0 < 150 }.suffix(baselineNights).sorted()
        guard recent.count >= minBaselineNights else { return nil }
        let mid = recent.count / 2
        return recent.count % 2 == 1 ? recent[mid] : (recent[mid - 1] + recent[mid]) / 2
    }

    /// The day's fraction (e.g. 0.02 = +2 %), or nil when neither signal can be judged.
    public static func fraction(restingHr: Double?, baselineHr: Double?, skinDeviationC: Double?) -> Double? {
        var total = 0.0
        var any = false
        if let hr = restingHr, let base = baselineHr, hr.isFinite, base.isFinite, hr > 20, hr < 150 {
            total += perBpm * (hr - base); any = true
        }
        if let dev = skinDeviationC, dev.isFinite, abs(dev) < 5 {
            total += perDegree * dev; any = true
        }
        guard any else { return nil }
        return min(limit, max(-limit, total))
    }
}
