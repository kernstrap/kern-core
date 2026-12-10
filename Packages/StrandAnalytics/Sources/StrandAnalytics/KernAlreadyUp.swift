import Foundation
import WhoopProtocol

// KernAlreadyUp.swift: LOCAL PATCH 177 (not upstream): no alarm for someone who is already up.
//
// The night rules (`KernWakeEvidence`) decide afterwards, when they can see whether sleep came back. The alarm
// has to be decided before it rings, so this asks for more: in the `windowSeconds` before the alarm, a stretch
// of plain wakefulness (the phone unlocked and seen by the app, or walking) that has lasted at least
// `upForSeconds` and is still going (its last sign under `currentSeconds` old). Signs a short gap apart (the
// phone put down to walk to the kitchen) count as one stretch. A few minutes on the phone at 7 and back to
// sleep does not qualify: the stretch is too short, or no longer current.
public enum KernAlreadyUp {
    /// How long before the alarm this may turn it off. LOCAL PATCH 181: 45 minutes (was 90). Up for 20
    /// minutes an hour and a half early and back to sleep after is a night wake, and it took the alarm.
    public static let windowSeconds = 45 * 60
    /// How long the wearer must have been plainly up.
    public static let upForSeconds = 20 * 60
    /// The stretch's last sign must be this recent.
    public static let currentSeconds = 10 * 60
    /// Signs this close together are one stretch.
    static let joinGapSeconds = 5 * 60
    /// How far back the caller should read phone events and steps.
    public static let lookbackSeconds = 3 * 3_600

    /// Whether `now` is in the stretch before `alarm` where this may act.
    public static func inWindow(now: Int, alarm: Int) -> Bool {
        alarm > now && alarm - now <= windowSeconds
    }

    /// The start of the current stretch of being up, when it qualifies; nil otherwise.
    public static func upSince(phone: [(start: Int, end: Int)], steps: [StepSample], now: Int) -> Int? {
        let signs = (phone + KernWakeEvidence.walking(steps))
            .map { (start: $0.start, end: min($0.end, now)) }
            .filter { $0.end >= $0.start }
            .sorted { $0.start < $1.start }
        var joined: [(start: Int, end: Int)] = []
        for s in signs {
            if let last = joined.last, s.start - last.end <= joinGapSeconds {
                joined[joined.count - 1].end = max(last.end, s.end)
            } else { joined.append(s) }
        }
        guard let current = joined.last(where: { now - $0.end <= currentSeconds }),
              current.end - current.start >= upForSeconds else { return nil }
        return current.start
    }
}
