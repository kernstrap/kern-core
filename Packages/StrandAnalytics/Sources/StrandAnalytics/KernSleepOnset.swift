import Foundation
import WhoopProtocol

// LOCAL PATCH (Kern): sleep onset from the strap's own micro-motion.
//
// The gravity spine calls a minute "still" when the per-sample gravity change stays under 0.01 g, and
// lying in bed reading a phone passes that. So a night started 15-30 minutes before the wearer slept.
// On the 5/MG the dynamic-acceleration channel tells the two apart: lying awake with a phone reads
// 10-40 mg per minute, real sleep a flat 6-7 mg, usually with one roll-over burst between them. Across
// nine nights the minute this finds landed within a few minutes of the strap's own "still" band state,
// and on 28 Nov at 03:59, one minute after the wearer said goodnight (the spine said 03:38).
extension SleepStager {
    /// How far into a night the onset may move (minutes).
    static let kernOnsetSearchMin = 90
    /// Minutes in the window that must be quiet for sleep to have started.
    static let kernOnsetWindowMin = 10
    static let kernOnsetQuietNeeded = 8
    /// A minute with fewer dynAccel samples than this carries no vote.
    static let kernOnsetMinSamples = 20

    /// The first minute of the night's leading stretch after which the wearer is quiet at their own
    /// sleep floor, or `start` when that cannot be told (no dynAccel, sparse data, or already quiet).
    /// It only ever moves the start later, never past `end - minSleepMin`.
    static func kernMicroMotionOnset(start: Int, end: Int, grav: [GravitySample]) -> Int {
        guard end - start > minSleepMin * 60 else { return start }
        let lo = grav.firstIndex { $0.ts >= start } ?? grav.endIndex
        var sum = [Double](), cnt = [Int]()
        let minutes = (end - start) / 60
        sum = [Double](repeating: 0, count: minutes); cnt = [Int](repeating: 0, count: minutes)
        var i = lo
        while i < grav.endIndex, grav[i].ts < end {
            let m = (grav[i].ts - start) / 60
            if m < minutes, let d = grav[i].dynAccel, d.isFinite, d >= 0 { sum[m] += d; cnt[m] += 1 }
            i += 1
        }
        let mean: [Double?] = (0..<minutes).map { cnt[$0] >= kernOnsetMinSamples ? sum[$0] / Double(cnt[$0]) : nil }
        let known = mean.compactMap { $0 }.sorted()
        // Too little channel data to know the night's floor: leave the spine's onset alone.
        guard known.count >= minutes / 2, known.count >= 60 else { return start }
        let floor = known[known.count / 2]
        let quiet = max(floor * 1.5, floor + 0.003)
        let quietAt: (Int) -> Bool = { m in mean[m].map { $0 <= quiet } ?? false }
        let lastStart = min(kernOnsetSearchMin, minutes - kernOnsetWindowMin)
        guard lastStart >= 0 else { return start }
        for m in 0...lastStart where quietAt(m) {
            let q = (m..<(m + kernOnsetWindowMin)).filter(quietAt).count
            if q >= kernOnsetQuietNeeded {
                let onset = start + m * 60
                return end - onset > minSleepMin * 60 ? onset : start
            }
        }
        return start
    }
}
