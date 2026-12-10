import Foundation
import WhoopProtocol

// AwakeStillness.swift: LOCAL PATCH 87 (not upstream): lying still awake is not a night.
//
// THE PROBLEM. The stager opens a sleep run on little posture change. An arm that rests while the wearer
// watches a film in bed barely changes posture, so the stretch is staged as sleep, deep and REM included.
// A real case (WHOOP MG, 26 Nov 2026): in bed with Netflix 02:26–03:51, stored as 73 minutes asleep.
// `QuietWakeHead` found no sleep onset in it and, by design, left the session as it was.
//
// THE SIGNAL. `dynAccel`, the strap's own gravity-removed motion, about once a second. Call a minute STILL
// when it has at least twenty samples and at most one of them above 20 mg. Asleep, the wrist goes fully
// still for long stretches; awake and watching, it never does for long. On the seven nights on record:
//   real nights (20–25 Nov)   72–82 % of minutes still, longest still run 32–61 minutes
//   26 Nov, Netflix in bed    6 % still, longest still run 2 minutes
// The 22 Nov night opened with forty restless minutes too, and still held a 48-minute still run later.
//
// THE RULE. A detected session with no run of ten still minutes is dropped. It is left alone when the
// stream is too thin to judge (under half its minutes with twenty samples, or a strap with no
// `dynAccel`), and when it starts within `SleepStager.nightContinuationGapMin` of the end of a session
// kept before it, since a restless tail after a stir belongs to that night.
public enum AwakeStillness {

    static let activeSampleG = 0.02
    static let maxActiveSamplesPerStillMinute = 1
    static let requiredStillRunMinutes = 10

    /// The sessions split into those kept and those dropped as still-but-awake. Order is kept.
    public static func partition(_ sessions: [SleepSession],
                                 gravity: [GravitySample]) -> (kept: [SleepSession], awake: [SleepSession]) {
        let continuationS = SleepStager.nightContinuationGapMin * 60
        var kept: [SleepSession] = []
        var awake: [SleepSession] = []
        var lastKeptEnd: Int? = nil
        for session in sessions.sorted(by: { $0.start < $1.start }) {
            let continuesNight = lastKeptEnd.map { session.start >= $0 - 60 && session.start - $0 <= continuationS } ?? false
            if !continuesNight, isAwake(session, gravity: gravity) {
                awake.append(session)
                continue
            }
            kept.append(session)
            lastKeptEnd = max(lastKeptEnd ?? session.end, session.end)
        }
        let awakeStarts = Set(awake.map(\.start))
        return (sessions.filter { !awakeStarts.contains($0.start) }, awake)
    }

    /// True when the motion stream can judge the session and shows no ten still minutes in a row.
    static func isAwake(_ session: SleepSession, gravity: [GravitySample]) -> Bool {
        let firstMinute = session.start / 60
        let count = (session.end - 1) / 60 - firstMinute + 1
        guard count >= requiredStillRunMinutes else { return false }
        var samples = [Int](repeating: 0, count: count)
        var active = [Int](repeating: 0, count: count)
        for sample in gravity where sample.ts >= session.start && sample.ts < session.end {
            guard let dyn = sample.dynAccel, dyn.isFinite, dyn >= 0 else { continue }
            let index = sample.ts / 60 - firstMinute
            samples[index] += 1
            if dyn > activeSampleG { active[index] += 1 }
        }
        let valid = samples.filter { $0 >= QuietWakeTail.minSamplesPerMinute }.count
        guard Double(valid) >= Double(count) * QuietWakeTail.minValidMinuteFraction else { return false }
        var run = 0
        for index in 0..<count {
            let still = samples[index] >= QuietWakeTail.minSamplesPerMinute
                && active[index] <= maxActiveSamplesPerStillMinute
            run = still ? run + 1 : 0
            if run >= requiredStillRunMinutes { return false }
        }
        return true
    }
}
