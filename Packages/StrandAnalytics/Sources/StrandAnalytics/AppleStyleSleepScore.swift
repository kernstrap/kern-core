import Foundation

// AppleStyleSleepScore.swift: LOCAL PATCH (not upstream): a night's score the way Apple Health scores it.
//
// WHAT APPLE PUBLISHES. Three parts: sleep duration (up to 50 points), bedtime consistency (up to 30,
// from when you fell asleep over the last 13 nights) and interruptions (up to 20, from how long and how
// often you were awake during sleep). Bands: Very Low 0–40, Low 41–60, OK 61–80, High 81–95, Very High
// 96 and up. (support.apple.com/guide/watch/view-your-sleep-score-apded441a669/watchos)
//
// WHAT APPLE DOES NOT PUBLISH. The sums inside each part. The three curves below are FITTED TO TWO NIGHTS
// as Health scored them, with Health's own inputs beside each part:
//                     20 Nov 2026                          21 Nov 2026
//   duration          6 h 47 m asleep           43 of 50   6 h 2 m asleep              34 of 50
//   bedtime           42 m earlier than average 30 of 30   1 h 51 m later than average  9 of 30
//   interruptions     11 wake-ups, 23 m total    7 of 20   about 7 m awake             16 of 20
//   • duration      50 × (asleep ÷ 7 h 20 m)², capped. Both nights fit to the point; a power of
//                   (asleep ÷ 8 h) fits neither pair, so the sleep need is not what Apple divides by.
//   • bedtime       (first fit, since replaced: see `score`) 30 at up to 45 min either side of the
//                   average, falling in a straight line to 0 at 2 h 19 m from it. Whether Apple penalises EARLY at all is not known: the one early
//                   night was inside the 45 minutes.
//   • interruptions 20 less 0.56 for each minute awake during sleep. Solving the two nights for minutes
//                   and wake-up count gives the count almost no weight (0.016 a wake-up), so it is left out.
// Two nights fix two points on each curve. Expect a point or two of difference from Health on others,
// and refit as more are on record.
public enum AppleStyleSleepScore {

    public static let minPriorNights = 3
    public static let maxPriorNights = 13
    /// Time asleep that earns all fifty duration points.
    // 441.3, not 440: Health gave 6 h 1 m 33 points and 6 h 2 m 34 (24 and 21 Nov 2026), and 6 h 47 m 43.
    public static let fullDurationMinutes = 441.3

    public struct Result: Equatable, Sendable {
        public let duration: Int
        /// nil when there are too few earlier nights to have an average bedtime.
        public let bedtime: Int?
        public let interruptions: Int
        public let total: Int
        /// Minutes after local midnight, in 0..<1440.
        public let averageBedtimeMinutes: Double?
        /// This night's bedtime minus the average, in minutes. Positive is later.
        public let bedtimeDeviationMinutes: Double?

        public var band: String {
            switch total {
            case ..<41: return "Very Low"
            case ..<61: return "Low"
            case ..<81: return "OK"
            case ..<96: return "High"
            default: return "Very High"
            }
        }
    }

    /// `bedtimeMinutes` and `priorBedtimeMinutes` are minutes after local midnight of falling asleep.
    ///
    /// `wakeUps` is the number of times awake for a minute or more during sleep. With it, interruptions
    /// are 20 less 1.12 a wake-up: the third night Health scored (22 Nov 2026, 36 m awake in 9 wake-ups,
    /// 11 of 20) broke the minutes rule, which gave 0. Counting wake-ups lands within 2 points on all
    /// three nights (9, 14, 10 against Health's 7, 16, 11); minutes alone cannot, as 36 m scored higher
    /// than 23 m. Without `wakeUps` the old minutes rule applies.
    public static func score(asleepMinutes: Double, awakeDuringSleepMinutes: Double, wakeUps: Int? = nil,
                             bedtimeMinutes: Double?, priorBedtimeMinutes: [Double]) -> Result {
        let share = max(0, min(1, asleepMinutes / fullDurationMinutes))
        let duration = Int((50 * share * share).rounded())
        let interruptions = wakeUps.map { Int(max(0, 20 - 1.12 * Double(max(0, $0))).rounded()) }
            ?? Int(max(0, 20 - 0.56 * max(0, awakeDuringSleepMinutes)).rounded())

        let prior = Array(priorBedtimeMinutes.suffix(maxPriorNights))
        var bedtime: Int?, average: Double?, deviation: Double?
        if let bedtimeMinutes, prior.count >= minPriorNights, let mean = circularMean(prior) {
            let off = circularDifference(bedtimeMinutes, mean)
            average = mean
            deviation = off
            // LOCAL PATCH 63, third night on record (22 Nov 2026): 2 h 1 m EARLIER than a 03:18 average
            // scored 24 of 30 in Health. So early does cost, at about a quarter of the rate for late:
            // 6 points over the 76 minutes past the free 45.
            // LOCAL PATCH 71, fourth night (24 Nov 2026): 51 m LATER than a 03:16 average scored 22 of 30,
            // where the 45 free minutes gave 28. With 21 Nov (1 h 51 m later, 9 of 30) that is a straight
            // line losing 13 points an hour from 14 minutes late, reaching 0 at about 2 h 33 m. Early keeps
            // its own line: free to 45 minutes (20 Nov, 42 m early, 30 of 30), then 0.08 a minute.
            // LOCAL PATCH 146, fifth night (29 Nov 2026): 4 h 2 m EARLIER than a 03:36 average scored 24 of 30
            // too, the same as 2 h 1 m early. So early stops costing at 6 points: the line above reaches 6 at
            // about 2 h, and nothing is lost beyond it. (Kern gave 14 by the uncapped line.)
            let lost = off < 0 ? min(6, 30 * max(0, -off - 45) / 94 * 0.25) : max(0, min(30, (off - 14.1) * 13 / 60))
            bedtime = Int(max(0, 30 - lost).rounded())
        }
        let total = bedtime.map { duration + $0 + interruptions }
            ?? Int((Double(duration + interruptions) / 70 * 100).rounded())
        return Result(duration: duration, bedtime: bedtime, interruptions: interruptions, total: total,
                      averageBedtimeMinutes: average, bedtimeDeviationMinutes: deviation)
    }

    /// The mean of clock times, which wrap at midnight: 23:30 and 00:30 average to 00:00, not 12:00.
    public static func circularMean(_ minutes: [Double]) -> Double? {
        guard !minutes.isEmpty else { return nil }
        var x = 0.0, y = 0.0
        for value in minutes {
            let angle = value / 1_440 * 2 * .pi
            x += cos(angle)
            y += sin(angle)
        }
        guard abs(x) > 1e-9 || abs(y) > 1e-9 else { return nil }
        let mean = (atan2(y, x) / (2 * .pi) * 1_440).truncatingRemainder(dividingBy: 1_440)
        let wrapped = mean < 0 ? mean + 1_440 : mean
        return wrapped >= 1_439.9995 ? 0 : wrapped
    }

    /// `a` minus `b` on the clock, in -720..<720.
    public static func circularDifference(_ a: Double, _ b: Double) -> Double {
        var off = (a - b).truncatingRemainder(dividingBy: 1_440)
        if off >= 720 { off -= 1_440 }
        if off < -720 { off += 1_440 }
        return off
    }
}
