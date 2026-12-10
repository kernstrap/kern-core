import Foundation
import WhoopProtocol

// QuietWakeTail.swift: LOCAL PATCH (not upstream): end a night where the sleeper actually woke.
//
// THE PROBLEM. `SleepStager.detectSleep` ends a session at the last sample of its gravity-stillness
// run. Stillness is judged on posture change (gravity delta < 0.01 g) over 15-minute windows, so a
// person who wakes and lies in bed on their phone (wrist propped, posture unchanged) stays "asleep"
// until they get up. A real night (WHOOP MG): the strap alarm fired at 09:30, the wearer stayed in bed
// on the phone, and the session ran on to 10:00.
//
// THE SIGNAL. The 5.0/MG also reports `dynAccel`, a gravity-removed motion magnitude, about once a
// second, which the stagers do not read. On that same night its per-minute mean sat at a flat floor of
// about 6.5 mg through sleep and at 25–67 mg from the minute the alarm fired: holding a phone is small
// motion with no posture change, invisible to the gravity delta and obvious in `dynAccel`.
//
// THE RULE. A post-pass over one finished session. It only ever moves the END earlier, never invents
// sleep, and leaves the night alone whenever it cannot find clear evidence:
//   • A minute is QUIET when its mean `dynAccel` is within a small multiple of the night's own floor
//     (the 20th percentile of the per-minute means), so the threshold travels with the wearer.
//   • The night ends after the last QUIET minute that closes a consolidated quiet window: 10 minutes,
//     at least 80% quiet.
//   • After a strap alarm has fired, a window must lie wholly after the alarm to count: six minutes,
//     five of them quiet. It was 20 minutes at 85% until 24 Nov 2026, when the wearer slept through the
//     10:30 buzz to 10:43 and the night was cut at 10:30. Four mornings awake after the alarm (20 to
//     23 Nov) show why the short window is safe: lying awake never reached the floor for more than two
//     minutes in any six (15 to 100 mg against a floor of 7), while the slept-through morning was back
//     at the floor the minute after the buzz.
//   • That short window only holds until the wearer is clearly up after the alarm: the first minute
//     that starts a ten-minute stretch with eight or more minutes above the quiet line (patch 142; it
//     was three in five). After that,
//     sleep again needs 20 minutes, 80 % of them close to the floor (1.25 × floor), which lying still
//     awake does not reach. LOCAL PATCH 78, 24 Nov 2026: up at 10:43, then lying awake 11:18 to 11:46
//     at 8 to 13 mg against a floor of 6.6, under the ordinary quiet line of 13 mg, and the six-minute
//     window had carried the night on to 11:47.
//   • An alarm that fired within ten minutes AFTER the detected end belongs to the night: the detector
//     often closes a night a minute or two before the buzz (21 Nov 2026: detected end 10:58, alarm
//     11:00, and without this the stirring at 10:48 ended the night twelve minutes early). The session
//     is extended to the alarm before the motion is judged, and an end AT an alarm is kept however
//     small the trim.
//   • No such window in the last three hours, a trim under five minutes, or a stream too sparse to
//     judge: the session is returned unchanged.
//   • A strap with no `dynAccel` (a WHOOP 4.0) gets only the alarm cap: an alarm that fired in the last
//     45 minutes of the session ends it.
public enum QuietWakeTail {

    static let lookbackMinutes = 180
    static let windowMinutes = 10
    nonisolated(unsafe) static var windowQuietFraction = 0.80   // LOCAL PATCH 69: set by `KernLearned`
    static let postAlarmWindowMinutes = 6
    static let postAlarmQuietFraction = 0.80
    // LOCAL PATCH 78: once up after the alarm, going back to sleep needs this much proof.
    // LOCAL PATCH 142: eight restless minutes in ten, not three in five. Rolling over in light sleep after
    // an alarm the wearer slept through met three in five, and the night then ended 15-32 minutes early
    // (45 of 135 replayed slept-through alarms; 17 with this, none of the real mornings moved). Getting up
    // is busier than that: 24 Nov's 10:43 is unchanged.
    static let upWindowMinutes = 10
    static let upActiveMinutes = 8
    static let backToSleepWindowMinutes = 20
    static let backToSleepQuietFraction = 0.80
    static let backToSleepFloorMultiple = 1.25
    static let minSamplesPerMinute = 20
    static let minValidMinuteFraction = 0.5
    static let quietFloorMultiple = 2.0
    static let quietFloorMarginG = 0.005
    static let minTrimSeconds = 300
    static let minRemainingSeconds = 3_600
    static let alarmOnlyCapSeconds = 45 * 60
    static let alarmAfterEndSeconds = 10 * 60

    /// `alarmFired`: unix seconds of strap alarm executions (event 57). Any order; ones outside the
    /// session are ignored.
    public static func trim(_ session: SleepSession, gravity: [GravitySample],
                            alarmFired: [Int] = []) -> SleepSession {
        guard session.end - session.start > minRemainingSeconds else { return session }
        // An alarm just after the detected end is what woke the sleeper: the night runs up to it.
        var session = session
        if let alarm = alarmFired.filter({ $0 > session.end && $0 - session.end <= alarmAfterEndSeconds }).min() {
            session = extended(session, to: alarm)
        }
        let alarms = alarmFired.filter { $0 > session.start && $0 <= session.end }.sorted()

        let newEnd = motionEnd(session, gravity: gravity, alarms: alarms)
            ?? alarmOnlyEnd(session, gravity: gravity, alarms: alarms)
        guard let newEnd, newEnd < session.end,
              session.end - newEnd >= minTrimSeconds || alarms.contains(newEnd),
              newEnd - session.start >= minRemainingSeconds else { return session }
        return clipped(session, to: newEnd)
    }

    static let postAlarmFragmentWindowSeconds = 90 * 60
    static let postAlarmFragmentMinSeconds = 45 * 60

    /// Lying still after the alarm is not a second sleep. A session that starts within ninety minutes
    /// after an alarm fired and is shorter than forty-five minutes is dropped; one that lasts is kept, so
    /// really going back to sleep still counts once it has gone on that long. From 21 Nov 2026: alarm
    /// 11:00, wearer awake in bed, a "sleep" of 11:20 to 11:38 was stored and joined onto the night.
    public static func droppingPostAlarmFragments(_ sessions: [SleepSession], alarmFired: [Int]) -> [SleepSession] {
        guard !alarmFired.isEmpty else { return sessions }
        return sessions.filter { session in
            guard session.end - session.start < postAlarmFragmentMinSeconds else { return true }
            return !alarmFired.contains { $0 <= session.start && session.start - $0 <= postAlarmFragmentWindowSeconds }
        }
    }

    /// The end the motion stream supports, or nil when the stream cannot be judged or shows no clear
    /// consolidated quiet window in the lookback.
    static func motionEnd(_ session: SleepSession, gravity: [GravitySample], alarms: [Int]) -> Int? {
        let firstMinute = session.start / 60
        let lastMinute = (session.end - 1) / 60
        let count = lastMinute - firstMinute + 1
        guard count >= windowMinutes else { return nil }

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
            counts[$0] >= minSamplesPerMinute ? sums[$0] / Double(counts[$0]) : nil
        }
        let valid = means.compactMap { $0 }.sorted()
        guard Double(valid.count) >= Double(count) * minValidMinuteFraction, let floor = percentile(valid, 0.20),
              floor > 0 else { return nil }
        let quietCeiling = max(floor * quietFloorMultiple, floor + quietFloorMarginG)
        let quiet: [Bool] = means.map { ($0 ?? .infinity) <= quietCeiling }
        let nearFloor: [Bool] = means.map { ($0 ?? .infinity) <= floor * backToSleepFloorMultiple }

        func windowHolds(endingAt index: Int, minutes: Int, fraction: Double, in marks: [Bool]? = nil) -> Bool {
            let marks = marks ?? quiet
            let lower = index - minutes + 1
            guard lower >= 0 else { return false }
            let quietCount = (lower...index).reduce(0) { $0 + (marks[$1] ? 1 : 0) }
            return Double(quietCount) >= Double(minutes) * fraction
        }

        // The first minute after an alarm (the buzz minute itself excluded) that starts a stretch of
        // clear movement: the wearer is up. nil when they never were inside the session.
        var upCache: [Int: Int?] = [:]
        func upIndex(after alarm: Int) -> Int? {
            if let cached = upCache[alarm] { return cached }
            let from = max(0, alarm / 60 - firstMinute + 1)
            var found: Int?
            if from + upWindowMinutes <= count {
                for index in from...(count - upWindowMinutes) where !quiet[index] {
                    let active = (index..<(index + upWindowMinutes)).reduce(0) { $0 + (quiet[$1] ? 0 : 1) }
                    if active >= upActiveMinutes { found = index; break }
                }
            }
            upCache[alarm] = found
            return found
        }

        let earliest = max(windowMinutes - 1, count - lookbackMinutes)
        var index = count - 1
        while index >= earliest {
            defer { index -= 1 }
            guard quiet[index] else { continue }
            let minuteStart = (firstMinute + index) * 60
            // The latest alarm at or before this minute decides how much proof this minute needs.
            if let alarm = alarms.last(where: { $0 <= minuteStart }) {
                if let up = upIndex(after: alarm), index >= up {
                    // Up after the alarm: only real sleep at the floor counts again (LOCAL PATCH 78).
                    guard index - backToSleepWindowMinutes + 1 >= up,
                          windowHolds(endingAt: index, minutes: backToSleepWindowMinutes,
                                      fraction: backToSleepQuietFraction, in: nearFloor) else { continue }
                } else {
                    let windowStart = (firstMinute + index - postAlarmWindowMinutes + 1) * 60
                    guard windowStart >= alarm,
                          windowHolds(endingAt: index, minutes: postAlarmWindowMinutes,
                                      fraction: postAlarmQuietFraction) else { continue }
                }
            } else {
                guard windowHolds(endingAt: index, minutes: windowMinutes,
                                  fraction: windowQuietFraction) else { continue }
            }
            let end = min(session.end, minuteStart + 60)
            // A quiet window that runs up to an alarm ends AT the alarm, not at the minute boundary after.
            if let alarm = alarms.first(where: { $0 > minuteStart && $0 < end }) { return alarm }
            return end
        }
        return nil
    }

    /// With no usable motion stream, an alarm that fired close to the session's end ends it.
    static func alarmOnlyEnd(_ session: SleepSession, gravity: [GravitySample], alarms: [Int]) -> Int? {
        let hasMotion = gravity.contains { $0.ts >= session.start && $0.ts < session.end && $0.dynAccel != nil }
        guard !hasMotion, let alarm = alarms.last, session.end - alarm <= alarmOnlyCapSeconds else { return nil }
        return alarm
    }

    /// The session with its last stage carried on to `newEnd`.
    static func extended(_ session: SleepSession, to newEnd: Int) -> SleepSession {
        guard newEnd > session.end, let last = session.stages.last else { return session }
        var stages = Array(session.stages.dropLast())
        stages.append(StageSegment(start: last.start, end: newEnd, stage: last.stage))
        let inBed = Double(newEnd - session.start)
        let awake = stages.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        return SleepSession(start: session.start, end: newEnd, efficiency: max(0, min(1, (inBed - awake) / inBed)),
                            stages: stages, restingHR: session.restingHR, avgHRV: session.avgHRV,
                            hrOnly: session.hrOnly)
    }

    static func clipped(_ session: SleepSession, to newEnd: Int) -> SleepSession {
        var stages: [StageSegment] = []
        for segment in session.stages where segment.start < newEnd {
            stages.append(StageSegment(start: segment.start, end: min(segment.end, newEnd), stage: segment.stage))
        }
        let inBed = Double(newEnd - session.start)
        let awake = stages.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        // Same definition the stagers use: asleep / in-bed, asleep = in-bed − wake.
        let efficiency = stages.isEmpty ? session.efficiency : max(0, min(1, (inBed - awake) / inBed))
        return SleepSession(start: session.start, end: newEnd, efficiency: efficiency, stages: stages,
                            restingHR: session.restingHR, avgHRV: session.avgHRV, hrOnly: session.hrOnly)
    }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))]
    }
}
