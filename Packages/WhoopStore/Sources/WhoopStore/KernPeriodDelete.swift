import GRDB

// LOCAL PATCH (Kern): delete one stretch of time instead of a whole device.
//
// The recordings AND what was computed from them go, so the next scoring pass cannot bring a night back
// from raw rows that stayed. What the wearer entered (journal answers, lab markers, weigh-ins, the lifting
// log, saved ECG readings) and per-device settings (calibration, day ownership) are kept.

extension DeviceRegistryStore {
    /// Tables by the column that places a row in time. `ts`/`startTs`/`bucketStart` rows go when that
    /// instant is in `[from, to)`: a night or workout that STARTED in the window goes whole, one that started
    /// after it stays. Day-keyed rows (`yyyy-MM-dd`, local) go for every day the window touches; the
    /// scoring pass re-derives the edge days from what is left.
    static let periodInstantTables: [(table: String, column: String)] = [
        ("hrSample", "ts"), ("rrInterval", "ts"), ("spo2Sample", "ts"), ("skinTempSample", "ts"),
        ("respSample", "ts"), ("gravitySample", "ts"), ("stepSample", "ts"), ("ppgHrSample", "ts"),
        ("event", "ts"), ("battery", "ts"), ("sleepStateSample", "ts"), ("ppgWaveformSample", "ts"),
        ("v18AuxSample", "ts"), ("appleStepHour", "ts"),
        ("sleepSession", "startTs"), ("dismissedSleep", "startTs"),
        ("workout", "startTs"), ("workoutEnergySource", "startTs"), ("workoutHeartRateFill", "startTs"),
        ("workoutRecording", "startTs"), ("workoutElevation", "startTs"), ("dismissedWorkout", "startTs"),
        ("activityCandidate", "startTs"), ("liveSession", "startTs"), ("rawBatch", "startTs"),
        ("whoopEnergyBucket", "bucketStart"), ("healthEnergyBucket", "bucketStart"),
    ]
    static let periodDayTables = [
        "dailyMetric", "appleDaily", "metricSeries", "scoreInputProvenance", "whoopDailyEnergy",
        "whoopEnergyHourly", "dayScanFingerprint",
    ]

    /// Deletes every listed device's rows in `[from, to)` (unix seconds) and its day rows for
    /// `fromDay...toDay` (local `yyyy-MM-dd`), in one transaction. Returns how many rows went.
    @discardableResult
    public func deletePeriod(deviceIds: [String], from: Int, to: Int, fromDay: String, toDay: String) throws -> Int {
        guard from < to, !deviceIds.isEmpty else { return 0 }
        return try dbQueue.write { db in
            var removed = 0
            for id in deviceIds {
                for (table, column) in Self.periodInstantTables {
                    try db.execute(sql: "DELETE FROM \(table) WHERE deviceId = ? AND \(column) >= ? AND \(column) < ?",
                                   arguments: [id, from, to])
                    removed += db.changesCount
                }
                for table in Self.periodDayTables {
                    try db.execute(sql: "DELETE FROM \(table) WHERE deviceId = ? AND day >= ? AND day <= ?",
                                   arguments: [id, fromDay, toDay])
                    removed += db.changesCount
                }
                // The cache-invalidation stamps for the touched UTC days go too, so those days are scanned again.
                try db.execute(sql: "DELETE FROM analysisInputRevision WHERE deviceId = ? AND utcDay >= ? AND utcDay <= ?",
                               arguments: [id, from / 86_400, (to - 1) / 86_400])
            }
            return removed
        }
    }
}

extension WhoopStore {
    /// LOCAL PATCH (Kern): `DeviceRegistryStore.deletePeriod`, off the main thread.
    @discardableResult
    public func deletePeriod(deviceIds: [String], from: Int, to: Int, fromDay: String, toDay: String) async throws -> Int {
        try DeviceRegistryStore(dbQueue: dbWriter).deletePeriod(deviceIds: deviceIds, from: from, to: to,
                                                                fromDay: fromDay, toDay: toDay)
    }
}
