import Foundation
import WhoopStore

/// LOCAL PATCH 148: a night stops changing an hour after it ended.
///
/// A night belongs to the day it ends on, and every offload during that day changes the day's raw inputs, so
/// the routine pass stages the night again each time. The detector judges each minute against the data
/// around it, so data from after the wake still moves minutes inside the night between asleep and awake: on
/// 30 Nov 2026 the night kept its 00:47 to 08:12 bounds while its time asleep went 422, 426, 429, 430, 436
/// minutes over the following hour and the sleep score moved four times after the wearer was up.
///
/// So on a routine pass a detected night that matches a stored one which ended `settleSeconds` or more ago
/// is replaced by the stored one. "Matches" is the same night with the same bounds give or take
/// `boundTolerance`: a night whose bounds really moved (the strap was out of reach overnight and its data
/// came in later, or a tap moved it) is taken as detected. A hand-edited night is not touched here; the
/// edit path already owns it. Full passes (a recipe rebuild, Recalculate, an edit) do not hold anything.
public enum SettledNight {
    public static let settleSeconds = 3_600
    /// LOCAL PATCH 156 (the audit of 1 Dec 2026): 5 min, was 20. The restaging this holds back leaves the
    /// bounds where they were (30 Nov: 00:47-08:12 every time); at 20 min it also froze real corrections of
    /// up to 20 min that came after the hour, a late lock or offload, a new wake rule.
    public static let boundTolerance = 5 * 60

    /// LOCAL PATCH 167: nights the wearer said were right ("Yes, right" on the morning question), by start.
    /// Such a night is held from the answer on, not an hour after its end: on 2 Dec 2026 the night was asked
    /// about, answered, and then restaged by the next three offloads, each moving the score. Set at launch
    /// from the app's saved answers, before any analysis. A confirmed night is held while the detected
    /// one keeps its start and does not run more than `confirmedEndSlack` past it (a real return to bed).
    nonisolated(unsafe) public static var confirmedStarts: Set<Int> = []
    public static let confirmedEndSlack = 45 * 60

    public struct Held: Equatable, Sendable {
        public let sessions: [CachedSleepSession]
        /// The stored rows that stood in for a detected night, so the day's totals can be taken from them.
        public let held: [CachedSleepSession]
    }

    public static func hold(detected: [CachedSleepSession], stored: [CachedSleepSession], now: Int) -> Held {
        hold(detected: detected, stored: stored, now: now, confirmed: confirmedStarts)
    }

    public static func hold(detected: [CachedSleepSession], stored: [CachedSleepSession], now: Int,
                            confirmed: Set<Int>) -> Held {
        func isConfirmed(_ s: CachedSleepSession) -> Bool {
            confirmed.contains { abs($0 - s.startTs) <= boundTolerance }
        }
        let settled = stored.filter { !$0.userEdited && ($0.endTs + settleSeconds <= now || isConfirmed($0)) }
        guard !settled.isEmpty, !detected.isEmpty else { return Held(sessions: detected, held: []) }
        var held: [CachedSleepSession] = []
        let sessions = detected.map { night -> CachedSleepSession in
            guard let match = settled.first(where: {
                guard abs($0.startTs - night.startTs) <= boundTolerance else { return false }
                if isConfirmed($0) { return night.endTs <= $0.endTs + confirmedEndSlack }
                return abs($0.endTs - night.endTs) <= boundTolerance
            }) else { return night }
            held.append(match)
            return match
        }
        return Held(sessions: sessions, held: held)
    }
}
