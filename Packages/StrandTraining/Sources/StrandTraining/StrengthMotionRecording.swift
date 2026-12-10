import Foundation

// LOCAL PATCH 205 (not upstream): wrist motion during a live strength session.
//
// The WHOOP 5.0/MG streams 100 Hz motion when it is sent START_RAW_DATA (81, body 01) followed by
// TOGGLE_IMU_MODE (106, body 01 01), and stops on STOP_RAW_DATA (82, body 01) + TOGGLE_IMU_MODE (106, body 01 00).
// The owner allowed exactly those two pairs, only while a live (not retrospective) strength session runs in Kern,
// only on a 5.0/MG, so reps can later be counted offline against the sets he logs. A stream that outlives its
// workout costs strap battery for nothing, so most of this type is about when NOT to record.
//
// Everything that decides is here, free of Bluetooth and of the app, so each safety check is a test:
//
// - check 1, start: a live session, the setting on, a connected 5/MG, nobody else's capture, enough battery.
//   A strap that connects later in the session is started then (the same plan, re-run on the bond).
// - check 2, one stop funnel: every way the session goes (finish, discard, cleared, replaced) arrives here as
//   "no live session" or "another session", and the plan stops. A strap switch latches the session as finished.
// - check 3, hard cap: `maxRecordingSeconds` after the session's FIRST start the stream stops and the session is
//   latched, so neither a reconnect nor a relaunch starts it again.
// - check 4, launch/restore: the persisted `Marker` says "the strap may be streaming for session X". A marker
//   whose session is not the live one gets the stop pair once (or is dropped when it cannot apply) and is
//   cleared; a marker whose session is still live after a relaunch re-arms it.
// - check 5, reconnect: the app forgets `streaming` with the link, so a live session re-sends start after it.
// - check 6, battery: no start below `startBatteryPercent`, stop below `stopBatteryPercent`.
// - check 7, the setting: off means nothing is started; a running stream is stopped.
// - check 9, other captures: while the Test Centre collector, a donation window or the research toggle holds
//   the stream, this neither starts nor stops on their behalf.
public enum StrengthMotionRecording {
    /// Check 3: the longest one session records, counted from its first start.
    public static let maxRecordingSeconds: Int64 = 3 * 3_600
    /// A session that began longer ago than this is not started at all: it is a forgotten or stale draft
    /// being resumed or saved, not a workout in progress.
    public static let staleSessionSeconds: Int64 = maxRecordingSeconds
    /// Check 6: the start floor and the lower stop floor (the gap keeps a level hovering at one edge from
    /// toggling the stream).
    public static let startBatteryPercent = 15.0
    public static let stopBatteryPercent = 10.0

    /// The live strength session as the recorder sees it.
    public struct Session: Equatable, Sendable {
        /// Stable across a relaunch: the draft's training session id.
        public var id: String
        /// The id the finished workout keeps (the draft id); the motion files are named after it.
        public var workoutId: String
        public var startedAtMs: Int64

        public init(id: String, workoutId: String, startedAtMs: Int64) {
            self.id = id
            self.workoutId = workoutId
            self.startedAtMs = startedAtMs
        }
    }

    /// Check 4: persisted from the first start until the session's recording is closed. While it exists the
    /// strap may be streaming for `sessionId`.
    public struct Marker: Codable, Equatable, Sendable {
        public var sessionId: String
        public var workoutId: String
        public var deviceId: String
        public var firstStartMs: Int64
        /// Latched by the cap or a strap switch: nothing more is started for this session.
        public var finished: Bool
        public var finishReason: String?

        public init(sessionId: String, workoutId: String, deviceId: String, firstStartMs: Int64,
                    finished: Bool = false, finishReason: String? = nil) {
            self.sessionId = sessionId
            self.workoutId = workoutId
            self.deviceId = deviceId
            self.firstStartMs = firstStartMs
            self.finished = finished
            self.finishReason = finishReason
        }

        /// The name of the motion file set for this workout.
        public var fileId: String { StrengthMotionRecording.fileId(workoutId: workoutId) }
    }

    public static func fileId(workoutId: String) -> String { "strength-\(workoutId)" }

    public struct Inputs: Equatable, Sendable {
        /// The live (not retrospective) strength session, nil when none runs.
        public var session: Session?
        /// The launch restore has finished, so "no session" really means none. Until then an orphaned marker
        /// is left alone: it may belong to the session about to be restored.
        public var sessionStateKnown: Bool
        /// Check 7: "Record wrist motion during strength workouts".
        public var enabled: Bool
        /// The connected strap is a WHOOP 5.0/MG.
        public var isWhoop5: Bool
        /// Bonded: commands can reach the strap.
        public var connected: Bool
        /// The app's id for the connected strap.
        public var deviceId: String
        /// Last known strap level, 0...100; nil when not known yet.
        public var batteryPercent: Double?
        /// A history offload is running; a start waits for it, a running stream is left alone.
        public var offloadInProgress: Bool
        /// Check 9: another raw capture (Test Centre collector, donation window, research toggle) holds the stream.
        public var otherCaptureActive: Bool
        /// This recorder holds the stream on the current link (false after any disconnect).
        public var streaming: Bool
        public var marker: Marker?
        public var nowMs: Int64

        public init(session: Session?, sessionStateKnown: Bool, enabled: Bool, isWhoop5: Bool, connected: Bool,
                    deviceId: String, batteryPercent: Double?, offloadInProgress: Bool, otherCaptureActive: Bool,
                    streaming: Bool, marker: Marker?, nowMs: Int64) {
            self.session = session
            self.sessionStateKnown = sessionStateKnown
            self.enabled = enabled
            self.isWhoop5 = isWhoop5
            self.connected = connected
            self.deviceId = deviceId
            self.batteryPercent = batteryPercent
            self.offloadInProgress = offloadInProgress
            self.otherCaptureActive = otherCaptureActive
            self.streaming = streaming
            self.marker = marker
            self.nowMs = nowMs
        }
    }

    /// Why nothing is recording, or why a stream stopped. The raw value goes into the strap log.
    public enum Reason: String, Equatable, Sendable {
        case noLiveSession = "no live strength session"
        case sessionChanged = "another session replaced it"
        case switchedOff = "switched off in Training settings"
        case notWhoop5 = "strap is not a WHOOP 5.0/MG"
        case notConnected = "strap not connected"
        case otherCapture = "another raw capture holds the stream"
        case batteryLow = "strap battery low"
        case capReached = "3 h cap reached"
        case strapSwitched = "strap switched"
        case staleSession = "session began more than 3 h ago"
        case waitingForSync = "waiting for the history sync to finish"
        case orphanedMarker = "marker left by a session that is no longer live"
    }

    public enum Command: Equatable, Sendable {
        /// Send the start pair and hold the stream.
        case start(Session)
        /// Send the stop pair and release the stream.
        case stop(Reason)
        /// Release the claim without writing: the research toggle keeps the stream on purpose (check 9).
        case release(Reason)
        /// Check 4: the stop pair once, for a marker left by a session that is gone. No claim is held.
        case orphanStop(Reason)
    }

    public enum MarkerChange: Equatable, Sendable {
        case keep
        case write(Marker)
        /// Remove the marker and close the workout's motion window.
        case clear(Marker)
    }

    public struct Plan: Equatable, Sendable {
        public var command: Command?
        public var marker: MarkerChange
        /// Why the stream is not (or no longer) wanted; nil while recording is wanted.
        public var idleReason: Reason?

        public init(command: Command?, marker: MarkerChange, idleReason: Reason?) {
            self.command = command
            self.marker = marker
            self.idleReason = idleReason
        }

        public var changesSomething: Bool { command != nil || marker != .keep }
    }

    /// Whether a live session should be recording right now, or the reason it should not.
    public static func idleReason(_ i: Inputs, session s: Session) -> Reason? {
        if !i.enabled { return .switchedOff }                                   // check 7
        if !i.isWhoop5 { return .notWhoop5 }
        if let m = i.marker, m.sessionId == s.id {
            if m.finished { return Reason(rawValue: m.finishReason ?? "") ?? .capReached }
            if i.connected, m.deviceId != i.deviceId { return .strapSwitched }  // check 2
            if i.nowMs - m.firstStartMs >= maxRecordingSeconds * 1_000 { return .capReached }   // check 3
        } else if i.nowMs - s.startedAtMs >= staleSessionSeconds * 1_000 {
            return .staleSession
        }
        if !i.connected { return .notConnected }
        if i.otherCaptureActive { return .otherCapture }                        // check 9
        if let battery = i.batteryPercent {                                     // check 6
            if i.streaming, battery < stopBatteryPercent { return .batteryLow }
            if !i.streaming, battery < startBatteryPercent { return .batteryLow }
        }
        if i.offloadInProgress, !i.streaming { return .waitingForSync }
        return nil
    }

    /// The one decision. The app applies the plan and runs this again until it changes nothing (a replaced
    /// session takes two rounds: stop the old one, then start the new one).
    public static func plan(_ i: Inputs) -> Plan {
        // Check 4 and check 2: a marker whose session is not the live one.
        if let m = i.marker, m.sessionId != i.session?.id {
            let reason: Reason = i.session == nil ? .noLiveSession : .sessionChanged
            // The stream on this link is that session's: stop it, whatever else holds.
            if i.streaming { return Plan(command: .stop(reason), marker: .clear(m), idleReason: reason) }
            // Until the launch restore is done, the marker may belong to the session about to come back.
            guard i.sessionStateKnown else { return Plan(command: nil, marker: .keep, idleReason: reason) }
            // Check 9: someone else's capture runs now; a stop would end theirs.
            if i.otherCaptureActive { return Plan(command: nil, marker: .clear(m), idleReason: reason) }
            // Not connected: keep the marker, so the stop goes out when the strap comes back.
            guard i.connected else { return Plan(command: nil, marker: .keep, idleReason: reason) }
            // The strap that was told to start is not this one: nothing here can stop it.
            guard i.isWhoop5, m.deviceId == i.deviceId else {
                return Plan(command: nil, marker: .clear(m), idleReason: reason)
            }
            return Plan(command: .orphanStop(.orphanedMarker), marker: .clear(m), idleReason: reason)
        }
        guard let s = i.session else {
            // No session and no marker: a held stream here would be a bug, so it is stopped all the same.
            return Plan(command: i.streaming ? .stop(.noLiveSession) : nil, marker: .keep,
                        idleReason: .noLiveSession)
        }
        // From here any marker belongs to the live session.
        if let reason = idleReason(i, session: s) {
            let latches = reason == .capReached || reason == .strapSwitched
            var marker = MarkerChange.keep
            if latches, let m = i.marker, !m.finished {
                var latched = m
                latched.finished = true
                latched.finishReason = reason.rawValue
                marker = .write(latched)
            }
            guard i.streaming else { return Plan(command: nil, marker: marker, idleReason: reason) }
            // The research toggle wants the stream left running; everything else stops it.
            let command: Command = reason == .otherCapture ? .release(reason) : .stop(reason)
            return Plan(command: command, marker: marker, idleReason: reason)
        }
        if i.streaming { return Plan(command: nil, marker: .keep, idleReason: nil) }
        let marker = i.marker ?? Marker(sessionId: s.id, workoutId: s.workoutId, deviceId: i.deviceId,
                                        firstStartMs: i.nowMs)
        return Plan(command: .start(s), marker: i.marker == nil ? .write(marker) : .keep, idleReason: nil)
    }
}
