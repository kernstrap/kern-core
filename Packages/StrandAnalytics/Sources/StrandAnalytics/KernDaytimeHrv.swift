import Foundation
import WhoopProtocol

// LOCAL PATCH (Kern): daytime HRV readings for Apple Health.
//
// Kern wrote one HRV value per night to Apple Health, while the Apple Watch it replaced wrote a short
// reading every few hours whenever the wearer sat still. The strap records beats all day, so this picks
// the same kind of reading from them: in each two-hour slot outside sleep, the 5-minute stretch with the
// calmest heart rate among those whose beats are clean and cover the window. It feeds only the Health
// export; recovery and Kern's own HRV keep using the night.
extension HRVAnalyzer {
    public struct KernSpotReading: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let sdnn: Double
    }

    public static let kernSpotSlotSeconds = 2 * 3_600
    public static let kernSpotWindowSeconds = 300
    public static let kernSpotStepSeconds = 60
    /// Share of the window's beats that must survive cleaning: movement shows up as rejected beats.
    public static let kernSpotMinCleanFraction = 0.9
    /// Share of the window the clean beats must cover.
    public static let kernSpotMinCoverage = 0.8
    /// Above this the wearer is not at rest, and a reading there says little.
    public static let kernSpotMaxHeartRate = 100.0

    /// One reading per finished slot in `[from, to)`, none for a slot that touches no usable stretch.
    /// `rr` must be sorted by time; `sleep` holds the intervals the nightly value already covers.
    public static func kernDaytimeSpotReadings(rr: [RRInterval], from: Int, to: Int,
                                               sleep: [(start: Int, end: Int)]) -> [KernSpotReading] {
        let slot = kernSpotSlotSeconds, win = kernSpotWindowSeconds
        var readings: [KernSpotReading] = []
        var s = from - ((from % slot) + slot) % slot
        if s < from { s += slot }
        var lo = 0
        while s + slot <= to {
            var candidates: [(hr: Double, start: Int, beats: ArraySlice<RRInterval>)] = []
            var w = s
            while w + win <= s + slot {
                defer { w += kernSpotStepSeconds }
                if sleep.contains(where: { $0.start < w + win && $0.end > w }) { continue }
                while lo < rr.count, rr[lo].ts < w { lo += 1 }
                var hi = lo
                while hi < rr.count, rr[hi].ts < w + win { hi += 1 }
                let beats = rr[lo..<hi]
                guard beats.count >= minBeats else { continue }
                let a = analyze(rawRR: beats.map { Double($0.rrMs) })
                guard let meanNN = a.meanNN, a.sdnn != nil, a.nInput > 0,
                      Double(a.nClean) / Double(a.nInput) >= kernSpotMinCleanFraction,
                      Double(a.nClean) * meanNN / 1000 / Double(win) >= kernSpotMinCoverage else { continue }
                let hr = 60_000 / meanNN
                guard hr <= kernSpotMaxHeartRate else { continue }
                candidates.append((hr, w, beats))
            }
            // Calmest first; the first one that also passes the export's trust gates is the reading.
            for c in candidates.sorted(by: { $0.hr != $1.hr ? $0.hr < $1.hr : $0.start < $1.start }) {
                if let sdnn = trustedSdnnForExport(Array(c.beats)).sdnn {
                    readings.append(.init(start: c.start, end: c.start + win, sdnn: sdnn))
                    break
                }
            }
            s += slot
        }
        return readings
    }
}
