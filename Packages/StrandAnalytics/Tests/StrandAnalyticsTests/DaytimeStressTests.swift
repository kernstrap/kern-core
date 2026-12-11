import XCTest
@testable import StrandAnalytics
import WhoopProtocol

final class DaytimeStressTests: XCTestCase {

    /// Fill one local hour-of-day with `n` 1 Hz HR samples at `bpm` (UTC, tz offset 0).
    private func hourHR(_ hour: Int, bpm: Int, n: Int = DaytimeStress.minHourHRSamples) -> [HRSample] {
        let base = hour * 3_600
        return (0..<n).map { HRSample(ts: base + $0, bpm: bpm) }
    }

    func testTheSlidingReadIsOptIn() {
        let (hr, rr) = wornMorning()
        // The Stress screen reads `hours` and draws its own timeline, so it must not pay for a second
        // pass of bucketing and an RMSSD per extra window. Default off means `timeline` IS `hours`.
        let plain = DaytimeStress.analyze(hr: hr, rr: rr)
        XCTAssertEqual(plain.timeline, plain.hours)
        XCTAssertGreaterThan(
            DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true).timeline.count,
            plain.hours.count)
    }

    /// A broken gravity record (NaN or infinite axis, CRC-valid) must not crash the Stress screen: the cache key
    /// converted each axis with `Int(_:)`, which traps on a non-finite value.
    func testANonFiniteGravityAxisDoesNotCrash() {
        let (hr, rr) = wornMorning()
        let gravity = [GravitySample(ts: 7 * 3_600, x: .nan, y: 0, z: 1),
                       GravitySample(ts: 7 * 3_600 + 1, x: 0, y: .infinity, z: 1),
                       GravitySample(ts: 7 * 3_600 + 2, x: 0, y: 0, z: 1e300)]
        let res = DaytimeStress.analyze(hr: hr, rr: rr, gravity: gravity)
        XCTAssertFalse(res.hours.isEmpty)
        XCTAssertNotEqual(DaytimeStress.gravityQuant(.nan), DaytimeStress.gravityQuant(0))
    }

    // MARK: - the half-step display timeline

    /// A plain worn morning: several waking hours of steady HR with a little R-R jitter.
    private func wornMorning() -> ([HRSample], [RRInterval]) {
        var hr: [HRSample] = []
        var rr: [RRInterval] = []
        for h in 7...11 {
            hr += hourHR(h, bpm: 60 + (h - 7) * 4)
            rr += hourRRVariable(h, rrMs: 900, jitter: 20)
        }
        return (hr, rr)
    }

    func testTimelineKeepsEveryHourlyPointExactlyAsScored() {
        let (hr, rr) = wornMorning()
        let res = DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true)
        // The sliding read must not restate the hours it slides between: a point on the hour has to
        // carry the same level it carried before this existed, or the curve would disagree with every
        // other surface that reads `hours`.
        let byStart = Dictionary(uniqueKeysWithValues: res.timeline.map { ($0.startTs, $0) })
        XCTAssertFalse(res.hours.isEmpty)
        for h in res.hours {
            XCTAssertEqual(byStart[h.startTs]?.level, h.level, "hour \(h.startTs) restated")
            XCTAssertEqual(byStart[h.startTs]?.maskedForActivity, h.maskedForActivity)
        }
    }

    func testTimelineAddsTheStraddlingMidpointsAndNothingElse() {
        let (hr, rr) = wornMorning()
        let res = DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true)
        XCTAssertGreaterThan(res.timeline.count, res.hours.count)
        let hourly = Set(res.hours.map(\.startTs))
        let extras = res.timeline.filter { !hourly.contains($0.startTs) }
        XCTAssertFalse(extras.isEmpty)
        // Every added point sits exactly half a window off the hour, which is what "slid" means. A
        // point anywhere else would mean the grid, not the phase, had moved.
        for e in extras {
            let offset = ((e.startTs % DaytimeStress.bucketSeconds) + DaytimeStress.bucketSeconds)
                % DaytimeStress.bucketSeconds
            XCTAssertEqual(offset, DaytimeStress.timelineStepSeconds)
        }
        XCTAssertEqual(res.timeline.map(\.startTs), res.timeline.map(\.startTs).sorted())
    }

    func testHourCountingIgnoresTheSlidingRead() {
        let (hr, rr) = wornMorning()
        let res = DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true)
        // Overlapping windows would count the same minute twice, so the minute total stays on the
        // non-overlapping hours. This is the assertion that fails first if someone later points
        // `highStressMinutes` at the denser series.
        let highHours = res.hours.filter { ($0.level ?? 0) >= DaytimeStress.highBandFloor }.count
        XCTAssertEqual(res.highStressMinutes, highHours * 60)
        XCTAssertEqual(res.activityMaskedHours, res.hours.filter(\.maskedForActivity).count)
    }

    func testASteadyDayScoresItsMidpointsLikeItsHours() {
        // Same HR every hour: with one shared reference the midpoints must land on the same level as
        // the hours they straddle. If the sliding pass ever derived its OWN calm reference, this is
        // where it would show up, as a curve that zigzags between two scales rather than tracking one.
        var hr: [HRSample] = []
        var rr: [RRInterval] = []
        for h in 8...12 { hr += hourHR(h, bpm: 66); rr += hourRRVariable(h, rrMs: 900, jitter: 20) }
        let res = DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true)
        let levels = Set(res.timeline.compactMap { $0.level.map { String(format: "%.6f", $0) } })
        XCTAssertLessThanOrEqual(levels.count, 1, "a flat day should not zigzag, got \(levels)")
    }

    func testTimelineMatchesTheKotlinTwinValueForValue() {
        // The other half of the oracle. The Kotlin `DaytimeStressTest` asserts these same literals for
        // this same scenario, so a change landing on ONE platform moves one of the two and fails here
        // or there. An oracle only guards the direction it is written in.
        let (hr, rr) = wornMorning()
        let res = DaytimeStress.analyze(hr: hr, rr: rr, includeTimeline: true)
        func render(_ points: [DaytimeStress.HourPoint]) -> String {
            points.map { "\($0.startTs):" + ($0.level.map { String(format: "%.6f", $0) } ?? "nil") }
                .joined(separator: " ")
        }
        // Floor = P10 of 60/64/68/72/76 = 61.6 bpm; each hour is its excess through `level(excessBPM:)`.
        XCTAssertEqual(render(res.hours),
                       "25200:0.500557 28800:0.775613 32400:1.133281 36000:1.541578 39600:1.943802")
        XCTAssertEqual(render(res.timeline),
                       "23400:0.500557 25200:0.500557 27000:0.775613 28800:0.775613 30600:1.133281 "
                       + "32400:1.133281 34200:1.541578 36000:1.541578 37800:1.943802 39600:1.943802")
        XCTAssertEqual(res.highStressMinutes, 0)
        XCTAssertFalse(res.sustainedHigh)
        XCTAssertEqual(res.sustainedRun, 0)
        XCTAssertEqual(res.peak?.startTs, 39600)
    }

    func testEmptyWhenNoHR() {
        XCTAssertEqual(DaytimeStress.analyze(hr: [], rr: []), .empty)
    }

    func testHourBelowGateIsUnscored() {
        // One waking hour with too few HR samples → present but unscored (honest gap).
        let hr = hourHR(9, bpm: 70, n: DaytimeStress.minHourHRSamples - 1)
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertTrue(r.scored.isEmpty, "an under-gate hour must not be scored")
    }

    func testScoresMapOntoZeroToThree() {
        // Three calm hours + one tense hour (high HR). All scored values stay within 0…3.
        var hr: [HRSample] = []
        hr += hourHR(8, bpm: 62)
        hr += hourHR(9, bpm: 60)
        hr += hourHR(10, bpm: 61)
        hr += hourHR(11, bpm: 95)   // the spike
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertFalse(r.scored.isEmpty)
        for p in r.scored {
            let lvl = p.level!
            XCTAssertGreaterThanOrEqual(lvl, 0)
            XCTAssertLessThanOrEqual(lvl, 3)
        }
        // The high-HR hour must be the day's peak and read above the calm hours.
        XCTAssertEqual(r.peak?.hour, 11)
        let calm = r.scored.first { $0.hour == 9 }!.level!
        let tense = r.scored.first { $0.hour == 11 }!.level!
        XCTAssertGreaterThan(tense, calm)
    }

    func testNonWakingHoursAreExcluded() {
        // A 3 am hour (outside 06:00–22:00) is never placed on the waking timeline.
        let hr = hourHR(3, bpm: 80) + hourHR(9, bpm: 60)
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertFalse(r.hours.contains { $0.hour == 3 })
        XCTAssertTrue(r.hours.contains { $0.hour == 9 })
    }

    func testSustainedHighFlagsAfterThreeConsecutiveHighHours() {
        // A calm morning, then three increasingly tense afternoon hours that finish HIGH.
        var hr: [HRSample] = []
        for h in [8, 9, 10] { hr += hourHR(h, bpm: 58) }   // calm baseline hours
        hr += hourHR(13, bpm: 120)
        hr += hourHR(14, bpm: 125)
        hr += hourHR(15, bpm: 130)
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertTrue(r.sustainedHigh, "three trailing HIGH hours should flag sustained stress")
        XCTAssertGreaterThanOrEqual(r.sustainedRun, DaytimeStress.sustainedHours)
    }

    func testFlatDayDoesNotFlagSustained() {
        // Every hour at the same HR → no hour is meaningfully elevated, no flag.
        var hr: [HRSample] = []
        for h in 8...16 { hr += hourHR(h, bpm: 64) }
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertFalse(r.sustainedHigh)
        // A flat day sits at its own calm floor: calm, not pinned high.
        if let mean = r.dayMean { XCTAssertLessThan(mean, DaytimeStress.calmBandCeiling) }
    }

    func testSleepHoursInTheWindowDoNotShiftTheWakingTimeline() {
        // Regression: the calm reference is built from the WAKING hours that are actually scored,
        // not the whole 24 h. The analysis window always starts at local midnight, so the current
        // day routinely carries several hours of sleep: the calmest, lowest-HR stretch of the day.
        // If those night hours leak into the reference they drag the "calm" anchor far below every
        // waking hour, inflating an ordinary calm day into sustained high stress (tripping the
        // passive Breathe nudge). So adding calm sleep hours to the input must NOT change the
        // waking timeline.
        let waking: [HRSample] = zip(6...17, [62, 64, 63, 65, 64, 63, 62, 64, 66, 63, 64, 65])
            .flatMap { hourHR($0.0, bpm: $0.1) }
        let sleep: [HRSample] = zip(0...5, [50, 51, 52, 51, 50, 53])
            .flatMap { hourHR($0.0, bpm: $0.1) }

        let wakingOnly = DaytimeStress.analyze(hr: waking, rr: [])
        let withSleep = DaytimeStress.analyze(hr: sleep + waking, rr: [])

        XCTAssertEqual(withSleep.sustainedHigh, wakingOnly.sustainedHigh,
            "sleep hours sharing the window must not change the sustained-high verdict")
        for h in 6...17 {
            guard let withLvl = withSleep.scored.first(where: { $0.hour == h })?.level,
                  let withoutLvl = wakingOnly.scored.first(where: { $0.hour == h })?.level else {
                XCTFail("waking hour \(h) should be scored in both runs"); continue
            }
            XCTAssertEqual(withLvl, withoutLvl, accuracy: 1e-9,
                "the night's sleep hours leaked into the daytime reference and shifted waking hour \(h)")
        }
        // The plain sanity check the bug violated: an ordinary calm day is not "sustained high".
        XCTAssertFalse(withSleep.sustainedHigh,
            "a calm desk day must not read as sustained high stress")
    }

    func testTimezoneOffsetShiftsWakingWindow() {
        // ts at UTC hour 4 with a +3 h offset lands at local hour 7 → inside waking hours.
        let hr = hourHR(4, bpm: 60)
        let r = DaytimeStress.analyze(hr: hr, rr: [], tzOffsetSeconds: 3 * 3_600)
        XCTAssertTrue(r.hours.contains { $0.hour == 7 })
    }

    func testDayRelativeIgnoresDaytimeRMSSD() {
        // Daytime RMSSD off the wrist is artifact-dominated (`daytimeRMSSDScoringEnabled`), so the
        // day-relative read is HR only: same HR, different variability, same level. RMSSD is still
        // reported per hour for display.
        var hr: [HRSample] = []
        var rr: [RRInterval] = []
        for h in [8, 9, 10, 11] { hr += hourHR(h, bpm: 65) }
        // High-variability (relaxed) hours vs one low-variability (tense) hour.
        rr += hourRRVariable(8, rrMs: 900, jitter: 40)
        rr += hourRRVariable(9, rrMs: 900, jitter: 40)
        rr += hourRRVariable(10, rrMs: 900, jitter: 40)
        rr += hourRRVariable(11, rrMs: 900, jitter: 2)   // suppressed HRV
        let r = DaytimeStress.analyze(hr: hr, rr: rr)
        let relaxed = r.scored.first { $0.hour == 9 }!
        let tense = r.scored.first { $0.hour == 11 }!
        XCTAssertEqual(tense.level!, relaxed.level!, accuracy: 1e-12)
        XCTAssertNotNil(tense.rmssd)
        XCTAssertLessThan(tense.rmssd!, relaxed.rmssd!)
    }

    // MARK: - Additional heart rate in bpm (2026-12 rework)

    /// A day held between `low` and `high` bpm across every waking hour, alternating per hour.
    private func flatDay(_ low: Int, _ high: Int) -> [HRSample] {
        (6...21).flatMap { hourHR($0, bpm: $0 % 3 == 0 ? low : ($0 % 3 == 1 ? (low + high) / 2 : high)) }
    }

    func testLevelCurveLandsExactlyOnTheBandEdges() {
        XCTAssertEqual(DaytimeStress.level(excessBPM: DaytimeStress.calmExcessBPM),
                       DaytimeStress.calmBandCeiling, accuracy: 1e-12)
        XCTAssertEqual(DaytimeStress.level(excessBPM: DaytimeStress.baselineRelativeHighMarginBPM),
                       DaytimeStress.highBandFloor, accuracy: 1e-12)
        XCTAssertLessThan(DaytimeStress.level(excessBPM: 0), DaytimeStress.calmBandCeiling,
                          "an hour at the calm floor itself must read calm")
    }

    func testACalmDayOf55To57ReadsCalmNotHigh() {
        // The audit case: the old day-relative read divided by the day's own ~1 bpm spread and put
        // 88 % of this day's hours in the HIGH band. In bpm, a 2 bpm wobble is calm.
        let r = DaytimeStress.analyze(hr: flatDay(55, 57), rr: [])
        XCTAssertEqual(r.scored.count, 16)
        for p in r.scored {
            XCTAssertLessThan(p.level!, DaytimeStress.calmBandCeiling, "hour \(p.hour) at \(p.meanHR!) bpm")
        }
        XCTAssertEqual(DaytimeStress.calmShare(r.hours), 1.0)
        XCTAssertEqual(r.highStressMinutes, 0)
        // The same day against a personal floor of 56 bpm is calm too.
        let floor = Baselines.foldHistory(Array(repeating: 56.0, count: 20), cfg: Baselines.daytimeHRCfg)
        let personal = DaytimeStress.analyze(hr: flatDay(55, 57), rr: [],
                                             mode: .baselineRelative(hr: floor, rmssd: nil))
        XCTAssertEqual(DaytimeStress.calmShare(personal.hours), 1.0)
    }

    func testWarmerDaysReadHigherAgainstTheSameFloor() {
        // Tracks a varying input: the SAME personal floor, six synthetic days at different pulse
        // levels. Each must recover a different, ordered stress, not the same one.
        let floor = Baselines.foldHistory(Array(repeating: 60.0, count: 20), cfg: Baselines.daytimeHRCfg)
        let pulses = [58, 62, 66, 70, 75, 85]
        let means: [Double] = pulses.map { bpm in
            DaytimeStress.analyze(hr: flatDay(bpm - 1, bpm + 1), rr: [],
                                  mode: .baselineRelative(hr: floor, rmssd: nil)).dayMean!
        }
        for i in 1..<means.count {
            XCTAssertGreaterThan(means[i], means[i - 1] + 0.05, "\(pulses[i]) bpm vs \(pulses[i - 1]) bpm: \(means)")
        }
        XCTAssertLessThan(means[0], DaytimeStress.calmBandCeiling)      // at the floor: calm
        XCTAssertLessThan(means[2], DaytimeStress.highBandFloor)        // +6: medium
        XCTAssertGreaterThan(means[2], DaytimeStress.calmBandCeiling)
        XCTAssertGreaterThan(means[5], DaytimeStress.highBandFloor)     // +25: high
    }

    func testDayRelativeRecoversSeveralInjectedElevations() {
        // Without history the day is its own floor, still in bpm: hours injected at +0, +4, +10,
        // +16 and +30 over a calm 60 bpm morning come back in order and in their bands.
        var hr: [HRSample] = []
        for h in 6...9 { hr += hourHR(h, bpm: 60) }
        let injected: [(hour: Int, bpm: Int)] = [(11, 64), (13, 70), (15, 76), (17, 90)]
        for (h, bpm) in injected { hr += hourHR(h, bpm: bpm) }
        let r = DaytimeStress.analyze(hr: hr, rr: [])
        let levels = injected.map { pair in r.scored.first { $0.hour == pair.hour }!.level! }
        for i in 1..<levels.count { XCTAssertGreaterThan(levels[i], levels[i - 1]) }
        XCTAssertLessThan(r.scored.first { $0.hour == 6 }!.level!, DaytimeStress.calmBandCeiling)
        XCTAssertLessThan(levels[0], DaytimeStress.calmBandCeiling)       // +4
        XCTAssertGreaterThan(levels[1], DaytimeStress.calmBandCeiling)    // +10
        XCTAssertLessThan(levels[1], DaytimeStress.highBandFloor)
        XCTAssertGreaterThan(levels[2], DaytimeStress.highBandFloor)      // +16
        XCTAssertGreaterThan(levels[3], levels[2])                        // +30
    }

    /// R-R for one hour with a controllable beat-to-beat jitter (drives RMSSD).
    private func hourRRVariable(_ hour: Int, rrMs: Int, jitter: Int, n: Int = 60) -> [RRInterval] {
        let base = hour * 3_600
        return (0..<n).map { RRInterval(ts: base + $0 * 50, rrMs: rrMs + ($0 % 2 == 0 ? jitter : -jitter)) }
    }

    // MARK: - Motion gate

    /// Gravity for one local hour. `activeFraction` of the records step far enough between
    /// consecutive samples to clear `WorkoutDetector.motionThreshold` (0.20 g L2); the rest hold
    /// still. The alternating ±step keeps every active record above the floor rather than only the
    /// first, so the produced active fraction matches `activeFraction` closely.
    private func hourGravity(_ hour: Int, activeFraction: Double, n: Int = 120) -> [GravitySample] {
        let base = hour * 3_600
        let activeCount = Int((Double(n) * activeFraction).rounded())
        return (0..<n).map { i in
            // 0.5 g of step per axis-pair is comfortably above the 0.20 walk floor when it alternates.
            let x = i < activeCount ? (i % 2 == 0 ? 0.5 : 0.0) : 0.0
            return GravitySample(ts: base + i * 30, x: x, y: 0, z: 1)
        }
    }

    func testEmptyGravityIsByteIdenticalToNoGravity() {
        // The degradation contract: with no motion channel NOTHING is masked and the read is
        // unchanged from the pre-gate behaviour.
        var hr: [HRSample] = []
        for h in [8, 9, 10, 11] { hr += hourHR(h, bpm: 60 + (h - 8) * 5) }
        let withoutGravity = DaytimeStress.analyze(hr: hr, rr: [])
        let withEmptyGravity = DaytimeStress.analyze(hr: hr, rr: [], gravity: [])
        XCTAssertEqual(withoutGravity, withEmptyGravity)
        XCTAssertEqual(withEmptyGravity.activityMaskedHours, 0)
        XCTAssertFalse(withEmptyGravity.hours.contains { $0.maskedForActivity })
    }

    func testAmbulatoryHourIsMaskedNotScored() {
        // Four hours; the 11:00 hour has an elevated HR AND is ambulatory. Without motion it scores
        // as the day's most "stressed" hour: the exact false positive the gate exists to remove.
        var hr: [HRSample] = []
        for h in [8, 9, 10] { hr += hourHR(h, bpm: 60) }
        hr += hourHR(11, bpm: 110)   // the walk

        let unGated = DaytimeStress.analyze(hr: hr, rr: [])
        XCTAssertNotNil(unGated.scored.first { $0.hour == 11 }?.level,
            "precondition: without gravity the ambulatory hour is scored as stress")

        var gravity: [GravitySample] = []
        for h in [8, 9, 10] { gravity += hourGravity(h, activeFraction: 0.0) }
        gravity += hourGravity(11, activeFraction: 1.0)

        let gated = DaytimeStress.analyze(hr: hr, rr: [], gravity: gravity)
        let masked = gated.hours.first { $0.hour == 11 }
        XCTAssertNotNil(masked)
        XCTAssertNil(masked?.level, "an ambulatory hour must not be scored")
        XCTAssertTrue(masked?.maskedForActivity ?? false,
            "the hour must report WHY it is unscored: masked, not noData")
        XCTAssertEqual(masked?.meanHR, 110, "the reading itself is still reported, only the score is withheld")
        XCTAssertEqual(gated.activityMaskedHours, 1)
    }

    func testStillHourIsStillScoredWhenGravityPresent() {
        // The gate must not swallow a genuinely sedentary day just because gravity was supplied.
        var hr: [HRSample] = []
        var gravity: [GravitySample] = []
        for h in [8, 9, 10, 11] {
            hr += hourHR(h, bpm: h == 11 ? 85 : 60)
            gravity += hourGravity(h, activeFraction: 0.0)
        }
        let r = DaytimeStress.analyze(hr: hr, rr: [], gravity: gravity)
        XCTAssertEqual(r.activityMaskedHours, 0, "a still day must have nothing masked")
        XCTAssertNotNil(r.scored.first { $0.hour == 11 }?.level,
            "a stationary elevated-HR hour is exactly what the timeline SHOULD score")
    }

    func testLightMovementBelowFractionDoesNotMask() {
        // A stray reach or one trip to the kitchen (under activityMaskFraction) is not exertion.
        var hr: [HRSample] = []
        var gravity: [GravitySample] = []
        for h in [8, 9, 10, 11] {
            hr += hourHR(h, bpm: 60)
            gravity += hourGravity(h, activeFraction: h == 10 ? 0.10 : 0.0)
        }
        let r = DaytimeStress.analyze(hr: hr, rr: [], gravity: gravity)
        XCTAssertEqual(r.activityMaskedHours, 0,
            "10 % ambulatory is below activityMaskFraction (0.30) and must not mask the hour")
    }

    func testTheGateReadsTheSmoothedIntensityTheWalkFloorIsCalibratedOn() {
        // A 1 Hz walk whose single records cross the 0.20 g floor only one time in four (25 %, under
        // the 30 % fraction) while its 10-second mean sits above it all hour, as `WorkoutDetector`
        // reads motion. Real walks looked like this, and the raw per-record count left them scored.
        var hr: [HRSample] = []
        var gravity: [GravitySample] = []
        for h in [8, 9, 10] {
            hr += hourHR(h, bpm: 60)
            gravity += hourGravity(h, activeFraction: 0.0)
        }
        hr += hourHR(11, bpm: 105)
        var x = 0.0
        for i in 0..<3_600 {
            x += i % 4 == 0 ? 0.5 : 0.12
            gravity.append(GravitySample(ts: 11 * 3_600 + i, x: x, y: 0, z: 1))
        }
        let r = DaytimeStress.analyze(hr: hr, rr: [], gravity: gravity)
        XCTAssertTrue(r.hours.first { $0.hour == 11 }?.maskedForActivity ?? false)
        XCTAssertNil(r.hours.first { $0.hour == 11 }?.level)
    }

    func testPostActivityShadowMasksOnlyWhileHRStaysElevated() {
        // The hour AFTER exertion is masked while its HR is still above the calm reference by
        // postActivityShadowBPM, and scored normally once it has recovered.
        func day(followingBPM: Int) -> DaytimeStress.Result {
            var hr: [HRSample] = []
            var gravity: [GravitySample] = []
            for h in [8, 9, 10, 13] {                       // still hours, set the ~60 bpm calm anchor
                hr += hourHR(h, bpm: 60)
                gravity += hourGravity(h, activeFraction: 0.0)
            }
            hr += hourHR(11, bpm: 120)                      // 11:00: the workout hour
            gravity += hourGravity(11, activeFraction: 1.0)
            hr += hourHR(12, bpm: followingBPM)             // 12:00: the shadow hour, now still
            gravity += hourGravity(12, activeFraction: 0.0)
            return DaytimeStress.analyze(hr: hr, rr: [], gravity: gravity)
        }
        // Still elevated well above the ~60 bpm calm reference → masked.
        let hot = day(followingBPM: 100)
        XCTAssertTrue(hot.hours.first { $0.hour == 12 }?.maskedForActivity ?? false,
            "an unrecovered post-exercise hour must be masked, not read as stress")
        // Back at the calm reference → the shadow self-limits and the hour is scored.
        let recovered = day(followingBPM: 60)
        XCTAssertFalse(recovered.hours.first { $0.hour == 12 }?.maskedForActivity ?? true,
            "once HR is back at the calm reference the shadow must not keep masking")
    }

    func testMaskedHoursAreExcludedFromTheCalmReference() {
        // An exertion hour must not drag the day's calm anchor upward, which would depress every
        // other hour's score. Same still hours, with and without an added ambulatory hour.
        var stillHR: [HRSample] = []
        var stillGravity: [GravitySample] = []
        for h in [8, 9, 10, 13] {
            stillHR += hourHR(h, bpm: h == 13 ? 80 : 60)
            stillGravity += hourGravity(h, activeFraction: 0.0)
        }
        let withoutWorkout = DaytimeStress.analyze(hr: stillHR, rr: [], gravity: stillGravity)

        var withHR = stillHR, withGravity = stillGravity
        withHR += hourHR(11, bpm: 130)
        withGravity += hourGravity(11, activeFraction: 1.0)
        let withWorkout = DaytimeStress.analyze(hr: withHR, rr: [], gravity: withGravity)

        let before = withoutWorkout.scored.first { $0.hour == 13 }?.level
        let after = withWorkout.scored.first { $0.hour == 13 }?.level
        XCTAssertNotNil(before); XCTAssertNotNil(after)
        XCTAssertEqual(before!, after!, accuracy: 1e-9,
            "a masked exertion hour leaked into the calm reference and moved an unrelated hour's score")
    }

    func testDifferentGravityDoesNotReuseAMemoizedResult() {
        // The analyze memo is keyed on the streams; two identical hr/rr days with DIFFERENT motion
        // must not share a cached Result.
        var hr: [HRSample] = []
        for h in [8, 9, 10] { hr += hourHR(h, bpm: 60) }
        hr += hourHR(11, bpm: 110)

        var still: [GravitySample] = []
        var moving: [GravitySample] = []
        for h in [8, 9, 10] {
            still += hourGravity(h, activeFraction: 0.0)
            moving += hourGravity(h, activeFraction: 0.0)
        }
        still += hourGravity(11, activeFraction: 0.0)
        moving += hourGravity(11, activeFraction: 1.0)

        let a = DaytimeStress.analyze(hr: hr, rr: [], gravity: still)
        let b = DaytimeStress.analyze(hr: hr, rr: [], gravity: moving)
        XCTAssertEqual(a.activityMaskedHours, 0)
        XCTAssertEqual(b.activityMaskedHours, 1, "the memo key ignored gravity and returned a stale Result")
    }

    // MARK: - Additivity: the `mode` parameter is opt-in, day-relative stays the default

    func testDayRelativeDefaultIsByteIdenticalToExplicitMode() {
        // The additive `mode` parameter defaults to `.dayRelative`. Confirms the implicit call
        // (every pre-existing call site, unmodified) and the explicit `.dayRelative` case produce a
        // BYTE-IDENTICAL `Result` (every field, not just the pre-existing ones) proving the new
        // mode is purely additive and never a silent behaviour change.
        var hr: [HRSample] = []
        for h in [8, 9, 10] { hr += hourHR(h, bpm: 58) }
        hr += hourHR(13, bpm: 120)
        hr += hourHR(14, bpm: 125)
        hr += hourHR(15, bpm: 130)
        var rr: [RRInterval] = []
        rr += hourRRVariable(9, rrMs: 900, jitter: 40)
        rr += hourRRVariable(14, rrMs: 900, jitter: 5)

        let implicit = DaytimeStress.analyze(hr: hr, rr: rr, tzOffsetSeconds: 3_600)
        let explicit = DaytimeStress.analyze(hr: hr, rr: rr, tzOffsetSeconds: 3_600, mode: .dayRelative)
        XCTAssertEqual(implicit, explicit,
            "omitting `mode` must be byte-identical to passing `.dayRelative` explicitly")
    }

    func testHighStressMinutesCountsAllHighBandHoursNotJustTheTrailingRun() {
        // An isolated morning spike, then a calm run ending the day: sustainedHigh only cares about
        // the TRAILING run (and must be false here, since the day ends calm), but highStressMinutes
        // is a day-wide tally and must still count the earlier spike hour. Proving it is computed
        // independently, not derived from sustainedRun.
        var hr: [HRSample] = []
        hr += hourHR(7, bpm: 130)   // isolated high spike
        hr += hourHR(8, bpm: 60)
        hr += hourHR(9, bpm: 60)
        hr += hourHR(10, bpm: 60)
        hr += hourHR(11, bpm: 60)   // trailing hour is calm -> NOT sustained
        let r = DaytimeStress.analyze(hr: hr, rr: [])

        XCTAssertFalse(r.sustainedHigh, "the trailing hour is calm, so sustained-high must not fire")
        let expectedHighHours = r.scored.filter { $0.level! >= DaytimeStress.highBandFloor }.count
        XCTAssertGreaterThan(expectedHighHours, 0, "the isolated morning spike should read as high band")
        XCTAssertEqual(r.highStressMinutes, expectedHighHours * (DaytimeStress.bucketSeconds / 60))
        XCTAssertFalse(r.hrOnlyFallback, "day-relative mode never sets the baseline-relative fallback flag")
    }

    // MARK: - Baseline-relative mode (Oura-style, vs a PERSONAL rolling baseline)
    //
    // Fixtures below use a 65 bpm personal HR baseline (matching the ~65 bpm pooled 10th-percentile
    // figure from the validated 26-day Oura-reference correlation. See
    // `DaytimeStress.baselineRelativeHighMarginBPM`) and elevations measured from it in terms of
    // that validated ~15 bpm margin, so the expected band crossings are exact, not approximate.

    func testBaselineRelativeModeRecoversMultipleInjectedElevations() {
        // Personal daytime-HR baseline: 20 constant "days" at 65 bpm converges the EWMA center to
        // exactly 65 (spread is folded but NOT used for the HR high-band threshold. See
        // baselineRelativeHighMarginBPM).
        let hrBaseline = Baselines.foldHistory(Array(repeating: 65.0, count: 20), cfg: Baselines.daytimeHRCfg)
        XCTAssertEqual(hrBaseline.baseline, 65.0, accuracy: 1e-6)

        // FOUR distinct injected HR elevations across the SAME day's waking hours. The repo's
        // derived-signal rule (CLAUDE.md "validate against the artifact, not one match") requires
        // recovering MULTIPLE injected values, not a single high-vs-low pair. 65 (at baseline), 72
        // (+7, mild), 80 (+15, exactly the validated margin), 95 (+30, well past it).
        let levels: [(hour: Int, bpm: Int)] = [(8, 65), (10, 72), (13, 80), (16, 95)]
        var hr: [HRSample] = []
        for (h, bpm) in levels { hr += hourHR(h, bpm: bpm) }

        let r = DaytimeStress.analyze(hr: hr, rr: [], mode: .baselineRelative(hr: hrBaseline, rmssd: nil))
        let scores = levels.map { pair in r.scored.first { $0.hour == pair.hour }!.level! }

        // Strictly increasing with the injected elevation: all four levels recovered, in order.
        for i in 1..<scores.count {
            XCTAssertGreaterThan(scores[i], scores[i - 1],
                "hour \(levels[i].hour) (\(levels[i].bpm) bpm) should score higher than hour \(levels[i - 1].hour) (\(levels[i - 1].bpm) bpm)")
        }
        // The at-baseline hour reads calm (the floor IS the calm level); +15 bpm (the compared
        // margin) lands exactly on highBandFloor; the most-elevated hour clears well past it.
        XCTAssertLessThan(scores[0], DaytimeStress.calmBandCeiling)
        XCTAssertEqual(scores[2], DaytimeStress.highBandFloor, accuracy: 0.01,
            "the validated +15 bpm margin should land exactly on highBandFloor")
        XCTAssertGreaterThan(scores.last!, DaytimeStress.highBandFloor)
        XCTAssertTrue(r.hrOnlyFallback, "rmssd: nil must flag the HR-only fallback")
    }

    func testBaselineRelativeCalmDayAtPersonalBaselineReadsLowNotHigh() {
        let hrBaseline = Baselines.foldHistory(Array(repeating: 65.0, count: 20), cfg: Baselines.daytimeHRCfg)
        var hr: [HRSample] = []
        for h in [8, 10, 13, 16] { hr += hourHR(h, bpm: 65) }   // every hour sits exactly at baseline
        let r = DaytimeStress.analyze(hr: hr, rr: [], mode: .baselineRelative(hr: hrBaseline, rmssd: nil))

        for p in r.scored {
            XCTAssertLessThan(p.level!, DaytimeStress.calmBandCeiling,
                "a day flat at the personal calm floor should read calm, not medium")
        }
        XCTAssertEqual(r.highStressMinutes, 0)
        XCTAssertFalse(r.sustainedHigh)
    }

    func testBaselineRelativeElevatedDayProducesHighStressMinutes() {
        let hrBaseline = Baselines.foldHistory(Array(repeating: 65.0, count: 20), cfg: Baselines.daytimeHRCfg)
        var hr: [HRSample] = []
        for h in 8...16 { hr += hourHR(h, bpm: 95) }   // +30 bpm: twice the validated high-band margin
        let r = DaytimeStress.analyze(hr: hr, rr: [], mode: .baselineRelative(hr: hrBaseline, rmssd: nil))

        XCTAssertGreaterThan(r.highStressMinutes, 0)
        XCTAssertEqual(r.highStressMinutes,
                      r.scored.filter { $0.level! >= DaytimeStress.highBandFloor }.count * (DaytimeStress.bucketSeconds / 60))
        for p in r.scored { XCTAssertGreaterThanOrEqual(p.level!, DaytimeStress.highBandFloor) }
    }

    func testBaselineRelativeNilRMSSDFallsBackToHROnlyAndFlagsDegraded() {
        // An imported, Oura-era day: no personal RMSSD baseline exists yet (rmssd: nil) and no
        // R-R stream is available either. The read must still complete honestly, never crash.
        let hrBaseline = Baselines.foldHistory(Array(repeating: 65.0, count: 20), cfg: Baselines.daytimeHRCfg)
        var hr: [HRSample] = []
        for h in [9, 14] { hr += hourHR(h, bpm: 80) }   // right at the validated +15 bpm margin
        let r = DaytimeStress.analyze(hr: hr, rr: [], mode: .baselineRelative(hr: hrBaseline, rmssd: nil))

        XCTAssertTrue(r.hrOnlyFallback)
        XCTAssertFalse(r.scored.isEmpty, "HR-only scoring must still produce a timeline")
        for p in r.scored { XCTAssertNotNil(p.level) }
    }

    func testBaselineRelativeUsesRMSSDBaselineWhenAvailable() {
        // Personal baselines: HR steady at 65 bpm, RMSSD steady at 40 ms (both spread-floored).
        let hrBaseline = Baselines.foldHistory(Array(repeating: 65.0, count: 20), cfg: Baselines.daytimeHRCfg)
        let rmssdBaseline = Baselines.foldHistory(Array(repeating: 40.0, count: 20), cfg: Baselines.daytimeRMSSDCfg)

        var hr: [HRSample] = []
        var rr: [RRInterval] = []
        for h in [9, 14] { hr += hourHR(h, bpm: 65) }        // HR AT baseline in both hours — isolates RMSSD
        rr += hourRRVariable(9, rrMs: 900, jitter: 40)        // normal variability
        rr += hourRRVariable(14, rrMs: 900, jitter: 2)        // suppressed HRV -> more stressed

        let r = DaytimeStress.analyze(hr: hr, rr: rr,
                                      mode: .baselineRelative(hr: hrBaseline, rmssd: rmssdBaseline))
        XCTAssertFalse(r.hrOnlyFallback, "an RMSSD baseline was supplied: no fallback")
        let normal = r.scored.first { $0.hour == 9 }!.level!
        let suppressed = r.scored.first { $0.hour == 14 }!.level!
        XCTAssertGreaterThan(suppressed, normal,
            "suppressed RMSSD vs. the personal baseline should read MORE stressed than normal variability")
    }
}
