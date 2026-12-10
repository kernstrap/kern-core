import Foundation

/// LOCAL PATCH 145: whether the strap's alarm needs writing again, or already holds what Kern would write.
///
/// Kern used to write the alarm on every reconnect, every app open and every night at 00:01, whatever the
/// strap already held. The strap keeps one alarm as an absolute instant, and the 5/MG readback that would
/// say what it holds is unverified, so Kern cannot ask before writing. Instead it remembers the last write
/// that went out on a ready link, and writes again only when something could have made the strap's copy
/// wrong or lost:
///
/// - the alarm Kern wants differs from the last one written (time, buzz length, feel, strap, or on/off);
/// - the strap was away for `reconnectGapSeconds` or more (it may have run flat or restarted), or the gap is
///   unknown (Kern was relaunched while it was away);
/// - the last write is `refreshSeconds` or older, so a copy lost without any sign is replaced at least twice
///   a day.
///
/// Every other trigger (an app open, a short reconnect, the 00:01 timer) leaves the strap alone. The phone
/// alarm is not gated by this: it is scheduled on every pass as before and stays the backup.
public enum StrapAlarmWriteGate {
    public static let reconnectGapSeconds = 30 * 60
    public static let refreshSeconds = 12 * 3_600

    /// What Kern wants the strap to hold. `epoch == nil` is "no alarm" (disarmed).
    public struct Intent: Equatable, Codable, Sendable {
        public let epoch: Int?
        public let buzzSeconds: Int
        public let feel: String
        public let deviceId: String
        public init(epoch: Int?, buzzSeconds: Int, feel: String, deviceId: String) {
            self.epoch = epoch; self.buzzSeconds = buzzSeconds; self.feel = feel; self.deviceId = deviceId
        }
    }

    /// The last write that went out on a ready link.
    public struct Written: Equatable, Codable, Sendable {
        public let intent: Intent
        public let at: Int
        public init(intent: Intent, at: Int) { self.intent = intent; self.at = at }
    }

    public enum Decision: Equatable, Sendable {
        case write(reason: String)
        case skip(reason: String)
        public var writes: Bool { if case .write = self { return true } else { return false } }
    }

    /// - Parameter reconnectGap: seconds the strap was away before the connect that triggered this pass;
    ///   `nil` when this pass is not a reconnect; `.some(nil)` when it is one but the gap is unknown.
    public static func decide(intent: Intent, last: Written?, now: Int, reconnectGap: Int??) -> Decision {
        guard let last else { return .write(reason: "no earlier write remembered") }
        if last.intent != intent { return .write(reason: "the alarm changed") }
        if let gap = reconnectGap {
            guard let gap else { return .write(reason: "reconnect after an unknown gap") }
            if gap >= reconnectGapSeconds { return .write(reason: "reconnect after \(gap / 60) min away") }
        }
        if now - last.at >= refreshSeconds || now < last.at {
            return .write(reason: "last write \((now - last.at) / 3_600) h ago")
        }
        return .skip(reason: "strap already has it (written \((now - last.at) / 60) min ago)")
    }
}
