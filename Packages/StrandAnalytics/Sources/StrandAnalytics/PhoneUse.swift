import Foundation
import WhoopProtocol

// PhoneUse.swift: LOCAL PATCH 88 (not upstream): a phone in use means the wearer is awake.
//
// THE SIGNAL. The iPhone app records when the phone unlocks and locks (`KernPhoneUse` in the app), only
// inside the wearer's night window and only from the system's own lock notifications, so it costs no
// battery. Events are stored under `deviceId` with the two kinds below.
//
// THE RULE. Unlocked time is awake time.
//   • An unlock with no lock after it lasts until the next unlock, at most `maxOpenSeconds` (the app may
//     have been stopped and missed the lock). One whose close is never seen within that counts only
//     `unclosedSeconds` (LOCAL PATCH 139).
//   • A detected session at least half of which the phone was unlocked is dropped: it was not sleep.
//   • Otherwise every unlocked stretch of 30 s or more inside it is marked awake, joined to any awake
//     stretch it touches, and the efficiency is worked out again. Phone time at the start or end of the
//     night moves that edge (patch 137).
// No events: nothing changes.
public enum PhoneUse {

    public static let deviceId = "kern-phone"
    public static let unlockedKind = "KERN_PHONE_UNLOCKED"
    public static let lockedKind = "KERN_PHONE_LOCKED"

    static let maxOpenSeconds = 3 * 3_600
    /// LOCAL PATCH 139. An unlock with no lock or unlock after it for `maxOpenSeconds` means the app stopped
    /// seeing the phone, not three hours of use: at 23:04:50 the phone unlocked, the strap link dropped at
    /// 23:05, and nothing was seen until 08:11, while the strap itself had the wearer asleep from 23:43.
    /// Counted as three hours, the unlock moved the night's start to 02:04:50 (patch 137). Every stretch
    /// that was really used closed within 70 minutes in a week of events; the two that never closed (26 Nov
    /// 05:22, 28 Nov 23:04) were both followed by sleep.
    static let unclosedSeconds = 10 * 60
    static let minAwakeSeconds = 30
    static let dropFraction = 0.5

    /// Unlocked stretches from the recorded events, in time order.
    public static func unlockedIntervals(_ events: [(ts: Int, kind: String)]) -> [(start: Int, end: Int)] {
        // At one timestamp an unlock sorts before a lock, so a lock and unlock written in the same second
        // close the stretch instead of opening one with no end (26 Nov 2026: 05:22:23 locked and unlocked,
        // read as three hours on the phone, which dropped the night).
        let sorted = events.filter { $0.kind == unlockedKind || $0.kind == lockedKind }
            .sorted { ($0.ts, $0.kind == lockedKind ? 1 : 0) < ($1.ts, $1.kind == lockedKind ? 1 : 0) }
        var out: [(start: Int, end: Int)] = []
        var openAt: Int? = nil
        func close(_ open: Int, at ts: Int?) -> (start: Int, end: Int) {
            guard let ts, ts - open <= maxOpenSeconds else { return (open, open + unclosedSeconds) }
            return (open, ts)
        }
        for event in sorted {
            if event.kind == unlockedKind {
                if let open = openAt { out.append(close(open, at: event.ts)) }
                openAt = event.ts
            } else if let open = openAt {
                out.append(close(open, at: event.ts))
                openAt = nil
            }
        }
        if let open = openAt { out.append(close(open, at: nil)) }
        return out.filter { $0.end > $0.start }
    }

    /// LOCAL PATCH 140: each unlocked stretch ends where the strap's own band state has the wearer asleep
    /// (state 2) for `asleepWitnessSeconds` in a row. A stretch is often inferred, not seen: from an unlock to
    /// the next unlock the app assumes the phone stayed in use, and a lock it missed while stopped makes that
    /// hours. The band state is the strap's own and independent of Kern's rules; with none (a WHOOP 4.0) the
    /// stretches are unchanged.
    static let asleepWitnessSeconds = 10 * 60
    public static func clippedBySleep(_ intervals: [(start: Int, end: Int)],
                                      band: [(ts: Int, state: Int)]) -> [(start: Int, end: Int)] {
        guard !band.isEmpty else { return intervals }
        return intervals.compactMap { iv in
            var lo = 0, hi = band.count
            while lo < hi { let m = (lo + hi) / 2; if band[m].ts < iv.start { lo = m + 1 } else { hi = m } }
            var runStart: Int? = nil, last = Int.min
            var k = lo
            while k < band.count, band[k].ts < iv.end {
                let b = band[k]
                if b.state == 2, let r = runStart, b.ts - last <= 60 {
                    if b.ts - r >= asleepWitnessSeconds { return r > iv.start ? (iv.start, r) : nil }
                } else if b.state == 2 { runStart = b.ts } else { runStart = nil }
                last = b.ts; k += 1
            }
            return iv
        }
    }

    /// LOCAL PATCH 154. The phone unlocked at 09:50 and stayed unlocked (no lock at the strap wakes of
    /// 10:00, 10:10 and 10:20), but the strap's band state read asleep until 10:22, so `clippedBySleep`
    /// erased the stretch and the night ran on. Lying still with the phone looks like sleep to the band. The
    /// stretches here are the ones the app actually saw: an unlock closed by a lock within `maxOpenSeconds`,
    /// or an unlock still open at `now` within that (the app samples the lock state at every strap wake, so
    /// a lock would have been recorded). An unlock followed by another unlock is left out: its lock was
    /// missed, which is what patch 140 guards against. Used only for the end of a night (`apply`'s
    /// `witnessed`).
    ///
    /// LOCAL PATCH 155 (the audit of 1 Dec 2026): a lock gets the time the app noticed it, which after the
    /// strap link dropped can be hours late (`KernPhoneUse.sample()` writes it at the next strap wake), and a
    /// stretch up to that lock would end a night the wearer slept on. From `heartbeatEra` on, the app writes
    /// `stillUnlockedKind` at strap wakes while the phone stays unlocked; a stretch then lasts only while the
    /// app kept seeing it, from one sighting to the next at most `maxSightingGapSeconds` apart, and ends at the
    /// last one before a longer silence. Stretches from before the era keep the patch 154 reading.
    public static let stillUnlockedKind = "KERN_PHONE_STILL_UNLOCKED"
    /// 1 Dec 2026 12:00 CET, before the first build that writes sightings.
    static let heartbeatEra = 1_796_122_800
    static let maxSightingGapSeconds = 15 * 60
    public static func witnessedIntervals(_ events: [(ts: Int, kind: String)], now: Int) -> [(start: Int, end: Int)] {
        let rank = { (k: String) in k == lockedKind ? 2 : k == stillUnlockedKind ? 1 : 0 }
        let sorted = events.filter { $0.kind == unlockedKind || $0.kind == lockedKind || $0.kind == stillUnlockedKind }
            .sorted { ($0.ts, rank($0.kind)) < ($1.ts, rank($1.kind)) }
        var out: [(start: Int, end: Int)] = []
        var openAt: Int? = nil, seen = 0
        func close(_ open: Int, at ts: Int) {
            if open < heartbeatEra {
                if ts - open <= maxOpenSeconds { out.append((open, ts)) }
            } else {
                out.append((open, ts - seen <= maxSightingGapSeconds ? ts : seen))
            }
        }
        for event in sorted {
            switch event.kind {
            case unlockedKind:
                if let open = openAt, open >= heartbeatEra { out.append((open, seen)) }   // its lock was missed
                openAt = event.ts; seen = event.ts
            case stillUnlockedKind:
                guard let open = openAt else { continue }
                if open >= heartbeatEra, event.ts - seen > maxSightingGapSeconds {
                    out.append((open, seen)); openAt = event.ts   // seen again after a silence: a new stretch
                }
                seen = event.ts
            default:
                if let open = openAt { close(open, at: event.ts) }
                openAt = nil
            }
        }
        if let open = openAt, now > open {
            if open < heartbeatEra {
                if now - open <= maxOpenSeconds { out.append((open, now)) }
            } else { close(open, at: now) }
        }
        return out.filter { $0.end > $0.start }
    }

    /// The sessions with phone time taken out: those mostly on the phone dropped, the rest with their
    /// unlocked stretches marked awake. `witnessed` (LOCAL PATCH 154) are stretches the app saw from unlock
    /// to lock, or still open now; one reaching the night's end moves the end to its unlock even where the
    /// band state had the wearer asleep.
    public static func apply(_ sessions: [SleepSession],
                             unlocked: [(start: Int, end: Int)],
                             witnessed: [(start: Int, end: Int)] = []) -> (kept: [SleepSession], awake: [SleepSession]) {
        guard !unlocked.isEmpty || !witnessed.isEmpty else { return (sessions, []) }
        var kept: [SleepSession] = []
        var awake: [SleepSession] = []
        for session in sessions {
            let inside = unlocked
                .map { (start: max($0.start, session.start), end: min($0.end, session.end)) }
                .filter { $0.end - $0.start >= minAwakeSeconds }
            let atEnd = witnessed
                .map { (start: max($0.start, session.start), end: min($0.end, session.end)) }
                .filter { $0.end - $0.start >= minAwakeSeconds }
            guard !inside.isEmpty || !atEnd.isEmpty else { kept.append(session); continue }
            let span = Double(session.end - session.start)
            let onPhone = Double(merged(inside).reduce(0) { $0 + $1.end - $1.start })
            if span > 0, onPhone / span >= dropFraction {
                awake.append(session)
                continue
            }
            // LOCAL PATCH 137: phone time at either edge of the night moves that edge.
            guard let edged = trimmedEdges(session, merged(inside), endEdge: merged(atEnd)) else {
                awake.append(session); continue
            }
            kept.append(markedAwake(edged, inside))
        }
        return (kept, awake)
    }

    /// LOCAL PATCH 137. An unlocked stretch that starts within `edgeSlackSeconds` of the night's start moves
    /// the start to when the phone locked; one that reaches within that of the end moves the end to the
    /// unlock. Repeated, so a chain of unlocks at bedtime all count. Nil when less than `minNightSeconds`
    /// would be left.
    static let edgeSlackSeconds = 120
    static let minNightSeconds = 30 * 60
    static func trimmedEdges(_ session: SleepSession, _ intervals: [(start: Int, end: Int)],
                             endEdge: [(start: Int, end: Int)] = []) -> SleepSession? {
        var start = session.start, end = session.end
        var moved = true
        while moved {
            moved = false
            for i in intervals where i.start <= start + edgeSlackSeconds && i.end > start && i.end < end {
                start = i.end; moved = true
            }
            for i in intervals + endEdge where i.end >= end - edgeSlackSeconds && i.start < end && i.start > start {
                end = i.start; moved = true
            }
        }
        if start == session.start && end == session.end { return session }
        guard end - start >= minNightSeconds else { return nil }
        let stages = session.stages.compactMap { st -> StageSegment? in
            let a = max(st.start, start), b = min(st.end, end)
            return b > a ? StageSegment(start: a, end: b, stage: st.stage) : nil
        }
        return SleepSession(start: start, end: end, efficiency: session.efficiency, stages: stages,
                            restingHR: session.restingHR, avgHRV: session.avgHRV, hrOnly: session.hrOnly)
    }

    static func merged(_ intervals: [(start: Int, end: Int)]) -> [(start: Int, end: Int)] {
        var out: [(start: Int, end: Int)] = []
        for i in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = out.last, i.start <= last.end {
                out[out.count - 1].end = max(last.end, i.end)
            } else { out.append(i) }
        }
        return out
    }

    static func markedAwake(_ session: SleepSession, _ intervals: [(start: Int, end: Int)]) -> SleepSession {
        guard !session.stages.isEmpty else { return session }
        var stages = session.stages
        for wake in merged(intervals) { stages = QuietWakeHead.carving(stages, wake: wake) }
        let inBed = Double(session.end - session.start)
        let awakeS = stages.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        let efficiency = inBed > 0 ? max(0, min(1, (inBed - awakeS) / inBed)) : session.efficiency
        return SleepSession(start: session.start, end: session.end, efficiency: efficiency, stages: stages,
                            restingHR: session.restingHR, avgHRV: session.avgHRV, hrOnly: session.hrOnly)
    }
}
