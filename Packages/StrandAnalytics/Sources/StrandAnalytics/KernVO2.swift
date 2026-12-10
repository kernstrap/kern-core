import Foundation

// LOCAL PATCH 94 (not upstream): the weekly VO₂max estimate (`vo2max_est`), Jurca 2005 fitted to the
// wearer's own Apple Watch readings.
//
// The estimate it replaces was Nes 2011 with a waist set (Uth 2004 without one). Neither formula has a
// body-size term strong enough, and both reward a low resting rate heavily. Jurca (`JurcaFitness`) has BMI
// and resting rate; on its own it read about 44.
//
// So the formula is anchored: for every Apple Watch reading of the last 183 days, the gap between it and
// Jurca evaluated on that day's body (weight, Apple resting rate over the 7 days before, age then) is
// taken, and the median gap is added to Jurca today. Over 58 readings the gap was −7.8, quartiles −8.1 and
// −7.4: the two moved together as the weight came down, so a fixed gap is what the data support. The
// activity category is held at one level everywhere, so it cancels out of the fitted estimate; what moves
// it is weight, resting rate and age. Without any Apple reading in the window the gap is nil and plain
// Jurca (level 1) is used.
//
// Known bias: the Apple resting rate is a daytime figure, a few beats above the strap's night minimum, so
// the estimate reads about 0.5 ml/kg/min high (0.03 MET a beat). Left in rather than guessed away.
public enum KernVO2 {

    /// One Apple Watch reading with the body it was measured on.
    public struct Anchor: Equatable, Sendable {
        public let day: String
        public let vo2max: Double
        public let weightKg: Double
        public let restingHR: Double

        public init(day: String, vo2max: Double, weightKg: Double, restingHR: Double) {
            self.day = day
            self.vo2max = vo2max
            self.weightKg = weightKg
            self.restingHR = restingHR
        }
    }

    /// How far back an Apple Watch reading still calibrates, the same as `PeakMETResolver.appleFreshnessDays`.
    public static let windowDays = 183
    /// The category Jurca is evaluated at. Any fixed one gives the same fitted estimate.
    static let level = JurcaFitness.ActivityLevel.level1
    /// Bounds on a result, ml/kg/min.
    static let range: ClosedRange<Double> = 10...80

    static func jurca(sex: String, age: Double, weightKg: Double, heightCm: Double, restingHR: Double) -> Double? {
        JurcaFitness.estimateMET(sex: sex, age: age, weightKg: weightKg, heightCm: heightCm,
                                 restingHR: restingHR, activityLevel: level)
            .map { $0 * PeakMETResolver.mlPerMET }
    }

    /// The median gap between the Apple Watch and Jurca over the anchors within `windowDays` of `today`,
    /// or nil without one. `age` is the wearer's age today; an anchor's age is taken back by the days since.
    public static func offset(anchors: [Anchor], sex: String, age: Double, heightCm: Double,
                              today: String) -> Double? {
        let gaps: [Double] = anchors.compactMap { a in
            guard a.vo2max.isFinite, a.vo2max > 0, a.day <= today else { return nil }
            let days = StrengthSession.daysBetween(a.day, and: today)
            guard days <= windowDays,
                  let j = jurca(sex: sex, age: age - Double(days) / 365.25, weightKg: a.weightKg,
                                heightCm: heightCm, restingHR: a.restingHR) else { return nil }
            return a.vo2max - j
        }
        guard !gaps.isEmpty else { return nil }
        let sorted = gaps.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// Today's estimate in ml/kg/min: Jurca on today's body plus the fitted gap (none when nil).
    public static func estimate(sex: String, age: Double, weightKg: Double, heightCm: Double,
                                restingHR: Double, offset: Double?) -> Double? {
        guard let j = jurca(sex: sex, age: age, weightKg: weightKg, heightCm: heightCm, restingHR: restingHR)
        else { return nil }
        return min(range.upperBound, max(range.lowerBound, j + (offset ?? 0)))
    }
}
