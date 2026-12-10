import Foundation
import WhoopProtocol

// SmartWake.swift: LOCAL PATCH (not upstream): wake the sleeper a little early, at a light moment.
//
// The strap alarm fires at one instant. A sleeper pulled out of deep sleep at that instant feels worse
// than one woken a few minutes earlier while already stirring. In the half hour before the alarm the
// phone looks at the strap's motion after every sync, and the first time the sleeper moves it brings
// the alarm forward to now.
//
// THE SIGNAL is the per-minute mean `dynAccel` the sleep rules read (`QuietWakeTail`). Asleep it sits at
// a floor (6 mg on the MG on record); turning over is tens to hundreds of mg. A sleeper who moves is in
// light sleep or a brief arousal, never in deep sleep.
//
// THE RULE never replaces the alarm, it only moves it earlier, and it does nothing unless every check
// passes:
//   • now is inside the window: from `windowMinutes` before the alarm to two minutes before it;
//   • the motion is fresh: the newest judged minute ended within `freshSeconds`;
//   • the hour before looks like sleep: at least `minBaselineMinutes` judged minutes, at least
//     `asleepQuietFraction` of them quiet (someone already up and about is left to the normal alarm);
//   • one of the newest `recentMinutes` minutes is a STIR: its mean is at least `stirFloorMultiple`
//     times the hour's floor and at least `stirMarginG` above it.
public enum SmartWake {

    public static let windowMinutes = 30
    static let closeSeconds = 120
    static let freshSeconds = 360
    static let baselineMinutes = 60
    static let minBaselineMinutes = 30
    static let asleepQuietFraction = 0.70
    static let recentMinutes = 3
    static let stirFloorMultiple = 3.0
    static let stirMarginG = 0.010

    /// Whether `now` is a moment the rule may act in.
    public static func inWindow(now: Int, alarm: Int) -> Bool {
        now >= alarm - windowMinutes * 60 && now <= alarm - closeSeconds
    }

    public static func shouldWake(gravity: [GravitySample], now: Int, alarm: Int) -> Bool {
        guard inWindow(now: now, alarm: alarm) else { return false }
        let lastMinute = now / 60 - 1                         // the newest minute that has ended
        let firstMinute = lastMinute - baselineMinutes - recentMinutes + 1
        let count = lastMinute - firstMinute + 1
        var sums = [Double](repeating: 0, count: count)
        var counts = [Int](repeating: 0, count: count)
        for sample in gravity {
            let index = sample.ts / 60 - firstMinute
            guard index >= 0, index < count, let dyn = sample.dynAccel, dyn.isFinite, dyn >= 0 else { continue }
            sums[index] += dyn
            counts[index] += 1
        }
        let means: [Double?] = (0..<count).map {
            counts[$0] >= QuietWakeTail.minSamplesPerMinute ? sums[$0] / Double(counts[$0]) : nil
        }
        guard let newest = means.lastIndex(where: { $0 != nil }),
              now - (firstMinute + newest + 1) * 60 <= freshSeconds else { return false }

        let recentFrom = max(0, newest - recentMinutes + 1)
        let baseline = means[..<recentFrom].compactMap { $0 }.sorted()
        guard baseline.count >= minBaselineMinutes,
              let floor = QuietWakeTail.percentile(baseline, 0.20), floor > 0 else { return false }
        let quietCeiling = max(floor * QuietWakeTail.quietFloorMultiple, floor + QuietWakeTail.quietFloorMarginG)
        let quiet = baseline.filter { $0 <= quietCeiling }.count
        guard Double(quiet) >= Double(baseline.count) * asleepQuietFraction else { return false }

        let stir = max(floor * stirFloorMultiple, floor + stirMarginG)
        return means[recentFrom...newest].contains { ($0 ?? 0) >= stir }
    }
}
