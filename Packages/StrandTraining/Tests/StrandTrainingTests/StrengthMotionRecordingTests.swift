import XCTest
@testable import StrandTraining

// LOCAL PATCH 205: one test per safety check of the strength-session motion recording.
final class StrengthMotionRecordingTests: XCTestCase {
    typealias R = StrengthMotionRecording
    let t0: Int64 = 1_800_000_000_000
    let session = R.Session(id: "S1", workoutId: "W1", startedAtMs: 1_800_000_000_000)

    func inputs(session: R.Session?? = nil, known: Bool = true, enabled: Bool = true, whoop5: Bool = true,
                connected: Bool = true, deviceId: String = "my-whoop", battery: Double? = 80,
                offload: Bool = false, other: Bool = false, streaming: Bool = false,
                marker: R.Marker? = nil, now: Int64? = nil) -> R.Inputs {
        R.Inputs(session: session ?? self.session, sessionStateKnown: known, enabled: enabled, isWhoop5: whoop5,
                 connected: connected, deviceId: deviceId, batteryPercent: battery, offloadInProgress: offload,
                 otherCaptureActive: other, streaming: streaming, marker: marker, nowMs: now ?? t0 + 60_000)
    }

    func marker(_ id: String = "S1", device: String = "my-whoop", first: Int64? = nil,
                finished: Bool = false) -> R.Marker {
        R.Marker(sessionId: id, workoutId: id == "S1" ? "W1" : "W-\(id)", deviceId: device,
                 firstStartMs: first ?? t0 + 60_000, finished: finished)
    }

    // Check 1
    func testStartsForALiveSessionOnAConnected5MGAndWritesTheMarker() {
        let plan = R.plan(inputs())
        XCTAssertEqual(plan.command, .start(session))
        XCTAssertEqual(plan.marker, .write(marker()))
        XCTAssertEqual(plan.marker, .write(R.Marker(sessionId: "S1", workoutId: "W1", deviceId: "my-whoop",
                                                    firstStartMs: t0 + 60_000)))
    }

    func testWaitsForTheStrapAndStartsWhenItConnectsLater() {
        XCTAssertNil(R.plan(inputs(connected: false)).command)
        XCTAssertEqual(R.plan(inputs(connected: false)).idleReason, .notConnected)
        XCTAssertEqual(R.plan(inputs(connected: true)).command, .start(session))
    }

    func testNeverStartsOnAWhoop4OrWithoutASession() {
        XCTAssertNil(R.plan(inputs(whoop5: false)).command)
        XCTAssertNil(R.plan(inputs(session: .some(nil))).command)
    }

    func testDoesNothingMoreWhileAlreadyStreaming() {
        let plan = R.plan(inputs(streaming: true, marker: marker()))
        XCTAssertFalse(plan.changesSomething)
        XCTAssertNil(plan.idleReason)
    }

    // Check 2
    func testEveryEndPathStopsAndClearsTheMarker() {
        // Finished, discarded or cleared all arrive as "no live session".
        let plan = R.plan(inputs(session: .some(nil), streaming: true, marker: marker()))
        XCTAssertEqual(plan.command, .stop(.noLiveSession))
        XCTAssertEqual(plan.marker, .clear(marker()))
    }

    func testAReplacedSessionStopsTheOldOneThenStartsTheNew() {
        let other = R.Session(id: "S2", workoutId: "W2", startedAtMs: t0)
        let first = R.plan(inputs(session: .some(other), streaming: true, marker: marker()))
        XCTAssertEqual(first.command, .stop(.sessionChanged))
        XCTAssertEqual(first.marker, .clear(marker()))
        let second = R.plan(inputs(session: .some(other), streaming: false, marker: nil))
        XCTAssertEqual(second.command, .start(other))
    }

    func testAStrapSwitchStopsAndLatchesTheSession() {
        let plan = R.plan(inputs(deviceId: "whoop-other", streaming: true, marker: marker()))
        XCTAssertEqual(plan.command, .stop(.strapSwitched))
        guard case .write(let latched) = plan.marker else { return XCTFail("expected a latched marker") }
        XCTAssertTrue(latched.finished)
        // And the new strap is never started for that session.
        XCTAssertNil(R.plan(inputs(deviceId: "whoop-other", marker: latched)).command)
        XCTAssertNil(R.plan(inputs(deviceId: "my-whoop", marker: latched)).command)
    }

    func testAHeldStreamWithNoSessionAndNoMarkerIsStoppedAnyway() {
        XCTAssertEqual(R.plan(inputs(session: .some(nil), streaming: true)).command, .stop(.noLiveSession))
    }

    // Check 3
    func testStopsAtTheThreeHourCapAndNeverRestarts() {
        let start = t0
        let justUnder = R.plan(inputs(streaming: true, marker: marker(first: start),
                                      now: start + R.maxRecordingSeconds * 1_000 - 1))
        XCTAssertNil(justUnder.command)
        let at = R.plan(inputs(streaming: true, marker: marker(first: start),
                               now: start + R.maxRecordingSeconds * 1_000))
        XCTAssertEqual(at.command, .stop(.capReached))
        guard case .write(let latched) = at.marker else { return XCTFail("expected a latched marker") }
        XCTAssertTrue(latched.finished)
        // A reconnect or relaunch later in the same session does not start it again.
        let later = R.plan(inputs(streaming: false, marker: latched, now: start + R.maxRecordingSeconds * 1_000 + 5))
        XCTAssertNil(later.command)
        XCTAssertEqual(later.idleReason, .capReached)
    }

    func testTheCapCountsFromTheFirstStartNotTheLatestReconnect() {
        // Two hours in, a reconnect re-sends start; one hour after that the cap still applies.
        let m = marker(first: t0)
        XCTAssertEqual(R.plan(inputs(marker: m, now: t0 + 2 * 3_600_000)).command, .start(session))
        XCTAssertEqual(R.plan(inputs(streaming: true, marker: m, now: t0 + 3 * 3_600_000)).command,
                       .stop(.capReached))
    }

    func testASessionThatBeganLongAgoIsNotStarted() {
        let old = R.Session(id: "S1", workoutId: "W1", startedAtMs: t0)
        let plan = R.plan(inputs(session: .some(old), now: t0 + R.staleSessionSeconds * 1_000))
        XCTAssertNil(plan.command)
        XCTAssertEqual(plan.idleReason, .staleSession)
    }

    // Check 4
    func testLaunchWithAnOrphanedMarkerSendsTheStopPairOnceAndClears() {
        let plan = R.plan(inputs(session: .some(nil), marker: marker()))
        XCTAssertEqual(plan.command, .orphanStop(.orphanedMarker))
        XCTAssertEqual(plan.marker, .clear(marker()))
        // Once cleared, nothing more is sent.
        XCTAssertNil(R.plan(inputs(session: .some(nil), marker: nil)).command)
    }

    func testAnOrphanedMarkerWaitsForTheRestoreAndForTheStrap() {
        XCTAssertFalse(R.plan(inputs(session: .some(nil), known: false, marker: marker())).changesSomething)
        XCTAssertFalse(R.plan(inputs(session: .some(nil), connected: false, marker: marker())).changesSomething)
    }

    func testAnOrphanedMarkerForAnotherStrapIsDroppedWithoutWriting() {
        let plan = R.plan(inputs(session: .some(nil), deviceId: "whoop-new", marker: marker()))
        XCTAssertNil(plan.command)
        XCTAssertEqual(plan.marker, .clear(marker()))
    }

    func testARestoredLiveSessionReArmsWithItsOriginalMarker() {
        let m = marker(first: t0)
        let plan = R.plan(inputs(marker: m, now: t0 + 600_000))
        XCTAssertEqual(plan.command, .start(session))
        XCTAssertEqual(plan.marker, .keep, "the first start time, and so the cap, survives the relaunch")
    }

    // Check 5
    func testAReconnectDuringTheSessionReSendsStart() {
        // The link dropped: the app no longer holds the stream, the marker is still there.
        XCTAssertEqual(R.plan(inputs(streaming: false, marker: marker())).command, .start(session))
    }

    // Check 6
    func testBatteryFloors() {
        XCTAssertNil(R.plan(inputs(battery: 14.9)).command)
        XCTAssertEqual(R.plan(inputs(battery: 14.9)).idleReason, .batteryLow)
        XCTAssertEqual(R.plan(inputs(battery: 15)).command, .start(session))
        // Between the floors a running stream keeps going…
        XCTAssertNil(R.plan(inputs(battery: 12, streaming: true, marker: marker())).command)
        // …and below 10 % it stops.
        XCTAssertEqual(R.plan(inputs(battery: 9.9, streaming: true, marker: marker())).command, .stop(.batteryLow))
        // An unknown level does not block the start.
        XCTAssertEqual(R.plan(inputs(battery: nil)).command, .start(session))
    }

    // Check 7
    func testTheSettingOffNeverStartsAndStopsARunningStream() {
        XCTAssertNil(R.plan(inputs(enabled: false)).command)
        XCTAssertEqual(R.plan(inputs(enabled: false, streaming: true, marker: marker())).command,
                       .stop(.switchedOff))
    }

    // Check 9
    func testAnotherCaptureIsNeitherStartedOverNorStopped() {
        XCTAssertNil(R.plan(inputs(other: true)).command)
        // An orphaned marker while another capture runs is cleared without a stop that would end theirs.
        let orphan = R.plan(inputs(session: .some(nil), other: true, marker: marker()))
        XCTAssertNil(orphan.command)
        XCTAssertEqual(orphan.marker, .clear(marker()))
        // The research toggle switched on mid-stream: release, do not write a stop.
        XCTAssertEqual(R.plan(inputs(other: true, streaming: true, marker: marker())).command,
                       .release(.otherCapture))
    }

    func testAStartWaitsForAHistorySyncButARunningStreamIsLeftAlone() {
        XCTAssertNil(R.plan(inputs(offload: true)).command)
        XCTAssertFalse(R.plan(inputs(offload: true, streaming: true, marker: marker())).changesSomething)
    }

    func testFileIdIsNamedAfterTheWorkout() {
        XCTAssertEqual(marker().fileId, "strength-W1")
    }
}
