// LOCAL PATCH 199 (upstream 24e317eaa)
import XCTest
import StrandCore
import StrandAnalytics
import WhoopStore
import WhoopProtocol

/// A confirmed suggestion (a pool swim the wearer accepted from "Did you train?") is saved with the
/// suggestion's average heart rate and no Effort. The recorded fill pass took only rows without heart rate and
/// the Effort rescore only rows that already had an Effort, so such a session showed no Effort for good, while
/// a run imported from Health Connect beside it did.
final class ConfirmedSuggestionEffortFillTests: XCTestCase {

    private let start = 1_794_932_442
    private var end: Int { start + 80 * 60 }

    private func store(bpm: Int) async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        let samples = stride(from: start, through: end, by: 60).map { HRSample(ts: $0, bpm: bpm) }
        try await store.insert(Streams(hr: samples), deviceId: "active")
        let day = StoreReader.localDayKey(Date(timeIntervalSince1970: TimeInterval(start)))
        _ = try await store.upsertDailyMetrics([
            DailyMetric(day: day, totalSleepMin: nil, efficiency: nil, deepMin: nil, remMin: nil,
                        lightMin: nil, disturbances: nil, restingHr: 45, avgHrv: nil, recovery: nil,
                        strain: nil, exerciseCount: nil)], deviceId: "active")
        return store
    }

    private func confirmedSwim(avgHr: Int?, strain: Double?) -> WorkoutRow {
        WorkoutRow(startTs: start, endTs: end, sport: "Pool Swimming",
                   source: WorkoutSource.confirmedSuggestionSource, durationS: Double(end - start),
                   energyKcal: nil, avgHr: avgHr, maxHr: nil, strain: strain, distanceM: nil,
                   zonesJSON: nil, notes: nil, steps: nil)
    }

    func testAConfirmedSessionWithHeartRateButNoEffortGetsItsEffort() async throws {
        let store = try await store(bpm: 140)
        let saved = confirmedSwim(avgHr: 138, strain: nil)
        _ = try await store.upsertWorkouts([saved], deviceId: "active")
        let reader = StoreReader(store: store, activeDeviceId: "active", registeredWhoopIds: [])

        let outcome = try await WorkoutHeartRateFills.fillRecorded(reader: reader, from: start - 3_600,
                                                                   to: end + 3_600, maxHR: 190, sex: "male")
        XCTAssertEqual(outcome.filled, 1, "the band covered the swim, so it is filled")

        let shown = await WorkoutHeartRateFills.overlay([saved], store: store)
        XCTAssertNotNil(shown.first?.strain, "the list shows the swim's Effort")
        XCTAssertEqual(shown.first?.avgHr, 138, "the heart rate the session was saved with stays as it was")
    }

    func testASessionWithHeartRateAndEffortIsLeftToTheRescore() async throws {
        let store = try await store(bpm: 140)
        _ = try await store.upsertWorkouts([confirmedSwim(avgHr: 138, strain: 9.5)], deviceId: "active")
        let reader = StoreReader(store: store, activeDeviceId: "active", registeredWhoopIds: [])

        let outcome = try await WorkoutHeartRateFills.fillRecorded(reader: reader, from: start - 3_600,
                                                                   to: end + 3_600, maxHR: 190, sex: "male")
        XCTAssertEqual(outcome.filled, 0, "a complete row needs no fill")
    }

    func testAConfirmedSessionTheBandMissedStaysWithoutEffort() async throws {
        let store = try await WhoopStore.inMemory()
        let saved = confirmedSwim(avgHr: 138, strain: nil)
        _ = try await store.upsertWorkouts([saved], deviceId: "active")
        let reader = StoreReader(store: store, activeDeviceId: "active", registeredWhoopIds: [])

        let outcome = try await WorkoutHeartRateFills.fillRecorded(reader: reader, from: start - 3_600,
                                                                   to: end + 3_600, maxHR: 190, sex: "male")
        XCTAssertEqual(outcome.filled, 0, "without a trace no Effort is made up")
        let shown = await WorkoutHeartRateFills.overlay([saved], store: store)
        XCTAssertNil(shown.first?.strain)
    }
}
