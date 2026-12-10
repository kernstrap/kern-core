import Foundation
import WhoopProtocol

/// LOCAL PATCH 176: how long the heart took to settle after sleep began, the Sleep page's "Heart settled".
///
/// The night's low is the five minutes that set its resting HR (`SleepStager.sessionRestingBin`, the one
/// rule). The time of that single bin is a poor readout: on a flat night the heart sits within a beat or two
/// of it for hours and the lowest five minutes can fall anywhere. "Settled" is therefore the first quarter
/// hour, counted from the session's start, whose mean came within `bandBpm` of the low, read as "settled
/// within" the end of that quarter hour. A readout only: it scores nothing and is stored nowhere, so it
/// needs no analysis migration.
public enum KernHeartSettle {
    public static let stepSeconds = 15 * 60
    public static let bandBpm = 3.0
    /// A quarter hour with fewer samples than this is a gap, not a reading.
    public static let minStepSamples = 5
    /// Later than this reads as settling late.
    public static let lateMinutes = 90
    /// "Usually" needs this many nights.
    public static let minUsualNights = 5

    public struct Night: Equatable, Sendable {
        public let start: Int
        public let end: Int
        /// The resting HR and the mean of its five minutes, and when those began.
        public let restingBpm: Int
        public let low: Double
        public let lowAt: Int
        /// Quarter-hour means from `start`; nil for a quarter hour that was a gap.
        public let curve: [Double?]
        /// Minutes from `start` to the END of the quarter hour that settled: it had settled within this long.
        public let settledAfterMinutes: Int
        public var settledLate: Bool { settledAfterMinutes > KernHeartSettle.lateMinutes }
    }

    public static func night(start: Int, end: Int, hr: [HRSample]) -> Night? {
        guard end > start,
              let bin = SleepStager.sessionRestingBin(start: start, end: end, hr: hr), let lowAt = bin.start else { return nil }
        let steps = max(1, (end - start + stepSeconds - 1) / stepSeconds)
        var sums = Array(repeating: 0, count: steps), counts = Array(repeating: 0, count: steps)
        for s in hr where s.ts >= start && s.ts <= end {
            let i = min((s.ts - start) / stepSeconds, steps - 1)
            sums[i] += s.bpm; counts[i] += 1
        }
        let curve: [Double?] = (0..<steps).map { counts[$0] >= minStepSamples ? Double(sums[$0]) / Double(counts[$0]) : nil }
        // The quarter hour holding the low is the latest it can have settled, even when that quarter's mean
        // sits more than the band above its lowest five minutes.
        let lowStep = min((lowAt - start) / stepSeconds, steps - 1)
        let first = curve.firstIndex { $0.map { $0 <= bin.mean + bandBpm } ?? false } ?? lowStep
        return Night(start: start, end: end, restingBpm: bin.bpm, low: bin.mean, lowAt: lowAt, curve: curve,
                     settledAfterMinutes: (min(first, lowStep) + 1) * stepSeconds / 60)
    }

    /// The median time to settle over these nights, or nil with fewer than `minUsualNights`.
    public static func usualMinutes(_ nights: [Night]) -> Int? {
        let m = nights.map(\.settledAfterMinutes).sorted()
        guard m.count >= minUsualNights else { return nil }
        let mid = m.count / 2
        return m.count % 2 == 1 ? m[mid] : (m[mid - 1] + m[mid]) / 2
    }
}
