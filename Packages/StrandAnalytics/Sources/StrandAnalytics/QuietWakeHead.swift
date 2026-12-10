import Foundation
import WhoopProtocol

// QuietWakeHead.swift: LOCAL PATCH (not upstream): start a night where the sleeper actually fell asleep.
//
// THE PROBLEM. The stager opens a session at the first stretch of little posture change, so sitting or
// lying still before sleep counts as sleep. A real night (WHOOP MG, 21 Nov 2026): the session opened at
// 04:14. The wearer was on the phone until about 04:25, lay awake turning, looked at the clock at 04:48
// and fell asleep after that. The first 36 minutes were staged light and deep.
//
// THE SIGNAL. The same per-minute mean `dynAccel` `QuietWakeTail` reads. On that night:
//   04:14–04:30   12–36 mg, never at the floor (phone in hand)
//   04:31–04:47   6 mg, flat (lying still, awake)
//   04:48         269 mg (turning over to look at the clock)
//   04:50 on      6 mg, flat; the pulse drops from 57–63 to 50–53 in the same five minutes
// Lying still awake and being asleep look the same minute by minute. What separates them is how the
// stretch ends: a still stretch that a large movement breaks within twenty minutes was not yet sleep.
//
// THE RULE. A post-pass over one finished session. It never moves the session's bounds: the session
// start stays the time in bed began, and everything before sleep is marked awake, so time in bed and
// time asleep are both right (the split Apple Health makes). It never invents sleep, and leaves the
// night alone whenever it cannot find clear evidence:
//   • QUIET is `QuietWakeTail`'s definition: a minute whose mean is within a small multiple of the
//     night's own floor (the 20th percentile of the per-minute means).
//   • A minute is a LARGE MOVEMENT when its mean is at least ten times that floor.
//   • Sleep starts at the first QUIET minute that opens 20 minutes which are at least 85% quiet and
//     hold no large movement. Sleep medicine calls the same idea latency to persistent sleep.
//   • No such stretch in the first two hours, a trim under five minutes, less than an hour left, or a
//     stream too sparse to judge: the session is returned unchanged.
// On the two nights on record sleep starts at 04:50, not 04:14 (the wearer's own account), and at 02:20,
// not 02:10.
//
// THE EARLY DOZE (patch 60). A sleeper turns over, and the rule above then throws the whole stretch away.
// A real night (22 Nov 2026): in bed 00:42, still from 01:14 with one turn at 01:17 and a stir at 01:35,
// awake and talking 01:57–02:06, asleep for good at 02:35. The rule gave 02:35 and counted the forty
// minutes from 01:14 as awake. Motion cannot tell that doze from the still-but-awake stretch of 21 Nov;
// the pulse can. On 22 Nov it fell from 68 to 62 as the stretch began; on 21 Nov it stayed at 56–57
// until the real onset. So, before the strict start, a twenty-minute stretch that is 85% quiet (large
// movements allowed) is sleep when its median pulse is at least five beats under the half hour before
// it. Sleep then starts at the first quiet minute after any large movement in the stretch's first ten
// minutes. Between that start and the strict one, a run of restless minutes that holds a large movement
// and lasts five minutes or more is marked awake; a shorter stir stays sleep. No pulse: the strict rule.
public enum QuietWakeHead {

    static let lookaheadMinutes = 120
    static let windowMinutes = 20
    nonisolated(unsafe) static var windowQuietFraction = 0.85   // LOCAL PATCH 69: set by `KernLearned`
    /// LOCAL PATCH: the wearer's own sensitivity (Settings › Sleep › Falling asleep), set by `OnsetSensitivity`.
    /// Ten times the floor suits a still sleeper; a restless one stirs that hard while already asleep.
    nonisolated(unsafe) static var largeMovementFloorMultiple = OnsetSensitivity.defaultMultiple
    nonisolated(unsafe) static var dozePulseDrop = 5.0          // LOCAL PATCH 69: set by `KernLearned`
    static let dozeReferenceMinutes = 30
    static let dozeMinPulseSamples = 30
    static let dozeSettleMinutes = 10
    static let wakeRunMinutes = 5
    static let wakeRunGapMinutes = 2

    /// `largeMultiple` (LOCAL PATCH): the large-movement line to judge by; the onset test tries several.
    public static func trim(_ session: SleepSession, gravity: [GravitySample], hr: [HRSample] = [],
                            largeMultiple: Double? = nil) -> SleepSession {
        guard session.end - session.start > QuietWakeTail.minRemainingSeconds,
              let motion = Motion(session, gravity: gravity, largeMultiple: largeMultiple ?? largeMovementFloorMultiple),
              let strict = motion.strictStart else { return session }
        let firstMinute = session.start / 60
        let doze = motion.dozeStart(before: strict, hr: hr, firstMinute: firstMinute)
        let index = doze ?? strict
        let newStart = max(session.start, (firstMinute + index) * 60)
        guard newStart - session.start >= QuietWakeTail.minTrimSeconds,
              session.end - newStart >= QuietWakeTail.minRemainingSeconds else { return session }
        let wakes = doze == nil ? [] : motion.wakeRuns(from: index, to: strict).map {
            (start: (firstMinute + $0.lowerBound) * 60, end: (firstMinute + $0.upperBound) * 60)
        }
        return clipped(session, from: newStart, wakes: wakes)
    }

    /// The start the motion stream alone supports (the strict rule), or nil when it cannot be judged or
    /// shows no persistent quiet stretch in the lookahead.
    static func motionStart(_ session: SleepSession, gravity: [GravitySample]) -> Int? {
        guard let motion = Motion(session, gravity: gravity), let index = motion.strictStart else { return nil }
        return max(session.start, (session.start / 60 + index) * 60)
    }

    /// The session's minutes judged quiet or large, against the night's own floor.
    struct Motion {
        let quiet: [Bool]
        let large: [Bool]

        /// The night's floor (mg) and per-minute means, kept for the onset test's picture.
        let floor: Double
        let means: [Double?]

        init?(_ session: SleepSession, gravity: [GravitySample],
              largeMultiple: Double = QuietWakeHead.largeMovementFloorMultiple) {
            let firstMinute = session.start / 60
            let count = (session.end - 1) / 60 - firstMinute + 1
            guard count >= QuietWakeHead.windowMinutes else { return nil }
            var sums = [Double](repeating: 0, count: count)
            var counts = [Int](repeating: 0, count: count)
            for sample in gravity where sample.ts >= session.start && sample.ts < session.end {
                guard let dyn = sample.dynAccel, dyn.isFinite, dyn >= 0 else { continue }
                let index = sample.ts / 60 - firstMinute
                sums[index] += dyn
                counts[index] += 1
            }
            // nil = a minute too thin to judge. It counts against a window, never for it.
            let means: [Double?] = (0..<count).map {
                counts[$0] >= QuietWakeTail.minSamplesPerMinute ? sums[$0] / Double(counts[$0]) : nil
            }
            let valid = means.compactMap { $0 }.sorted()
            guard Double(valid.count) >= Double(count) * QuietWakeTail.minValidMinuteFraction,
                  let floor = QuietWakeTail.percentile(valid, 0.20), floor > 0 else { return nil }
            let quietCeiling = max(floor * QuietWakeTail.quietFloorMultiple, floor + QuietWakeTail.quietFloorMarginG)
            let largeMovement = floor * largeMultiple
            self.floor = floor
            self.means = means
            quiet = means.map { ($0 ?? .infinity) <= quietCeiling }
            large = means.map { ($0 ?? 0) >= largeMovement }
        }

        private func mostlyQuiet(_ window: Range<Int>) -> Bool {
            Double(window.reduce(0) { $0 + (quiet[$1] ? 1 : 0) }) >= Double(QuietWakeHead.windowMinutes) * QuietWakeHead.windowQuietFraction
        }

        /// First quiet minute opening twenty minutes that are mostly quiet and hold no large movement.
        var strictStart: Int? {
            let lastOpening = min(quiet.count - QuietWakeHead.windowMinutes, QuietWakeHead.lookaheadMinutes)
            guard lastOpening >= 0 else { return nil }
            for index in 0...lastOpening where quiet[index] {
                let window = index..<(index + QuietWakeHead.windowMinutes)
                if !window.contains(where: { large[$0] }), mostlyQuiet(window) { return index }
            }
            return nil
        }

        /// An earlier stretch the pulse says was sleep, as a minute index, or nil.
        func dozeStart(before strict: Int, hr: [HRSample], firstMinute: Int) -> Int? {
            guard strict > 0, !hr.isEmpty else { return nil }
            func median(_ minutes: Range<Int>) -> Double? {
                let from = (firstMinute + minutes.lowerBound) * 60, to = (firstMinute + minutes.upperBound) * 60
                let values = hr.filter { $0.ts >= from && $0.ts < to && $0.bpm > 30 }.map { Double($0.bpm) }.sorted()
                guard values.count >= QuietWakeHead.dozeMinPulseSamples else { return nil }
                return values[values.count / 2]
            }
            for index in 0..<strict where quiet[index] {
                let window = index..<(index + QuietWakeHead.windowMinutes)
                guard window.upperBound <= quiet.count, mostlyQuiet(window),
                      let before = median((index - QuietWakeHead.dozeReferenceMinutes)..<index),
                      let during = median(window), before - during >= QuietWakeHead.dozePulseDrop else { continue }
                // Past the turning-over that so often follows lying down.
                let settle = index..<(index + QuietWakeHead.dozeSettleMinutes)
                guard let lastLarge = settle.last(where: { large[$0] }) else { return index }
                return ((lastLarge + 1)..<strict).first { quiet[$0] }
            }
            return nil
        }

        /// Restless runs between the doze and the strict start that were long enough to be awake.
        func wakeRuns(from: Int, to: Int) -> [Range<Int>] {
            var runs: [Range<Int>] = []
            var index = from
            while index < to {
                guard large[index] else { index += 1; continue }
                var end = index + 1, gap = 0, cursor = index + 1
                while cursor < to, gap <= QuietWakeHead.wakeRunGapMinutes {
                    if quiet[cursor] { gap += 1 } else { gap = 0; end = cursor + 1 }
                    cursor += 1
                }
                if end - index >= QuietWakeHead.wakeRunMinutes { runs.append(index..<end) }
                index = end
            }
            return runs
        }
    }

    /// The session with everything before `newStart` as one awake stretch.
    static func clipped(_ session: SleepSession, from newStart: Int,
                        wakes: [(start: Int, end: Int)] = []) -> SleepSession {
        guard !session.stages.isEmpty else { return session }
        var stages = [StageSegment(start: session.start, end: newStart, stage: "wake")]
        for segment in session.stages where segment.end > newStart {
            // An awake stretch that carries on past the new start is one stretch, not two.
            if stages.count == 1, segment.stage == "wake", segment.start <= newStart {
                stages[0] = StageSegment(start: session.start, end: segment.end, stage: "wake")
            } else {
                stages.append(StageSegment(start: max(segment.start, newStart), end: segment.end, stage: segment.stage))
            }
        }
        for wake in wakes { stages = carving(stages, wake: wake) }
        let inBed = Double(session.end - session.start)
        let awake = stages.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        // Same definition the stagers use: asleep / in-bed, asleep = in-bed − wake.
        let efficiency = stages.isEmpty ? session.efficiency : max(0, min(1, (inBed - awake) / inBed))
        return SleepSession(start: session.start, end: session.end, efficiency: efficiency, stages: stages,
                            restingHR: session.restingHR, avgHRV: session.avgHRV, hrOnly: session.hrOnly)
    }

    /// `stages` with `wake` cut into it as an awake stretch, joined to any awake stretch it touches.
    static func carving(_ stages: [StageSegment], wake: (start: Int, end: Int)) -> [StageSegment] {
        var out: [StageSegment] = []
        var placed = false
        func add(_ segment: StageSegment) {
            guard segment.end > segment.start else { return }
            if let last = out.last, last.stage == segment.stage, last.end == segment.start {
                out[out.count - 1] = StageSegment(start: last.start, end: segment.end, stage: last.stage)
            } else { out.append(segment) }
        }
        for segment in stages {
            guard segment.end > wake.start, segment.start < wake.end else { add(segment); continue }
            add(StageSegment(start: segment.start, end: max(segment.start, wake.start), stage: segment.stage))
            if !placed {
                add(StageSegment(start: max(wake.start, segment.start), end: wake.end, stage: "wake"))
                placed = true
            }
            add(StageSegment(start: min(segment.end, wake.end), end: segment.end, stage: segment.stage))
        }
        return out
    }
}
