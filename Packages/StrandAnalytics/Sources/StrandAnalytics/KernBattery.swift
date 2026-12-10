import Foundation

/// LOCAL PATCH 75: what the Battery page says about the strap's stored charge readings: when it was
/// last charged, how fast it drains, and what a stretch of time (a night) cost. Pure, so it is tested.
public enum KernBattery {
    public struct Charge: Equatable, Sendable {
        /// When the rise began and when it ended (the peak), unix seconds.
        public let startTs: Int
        public let endTs: Int
        public let fromPct: Double
        public let toPct: Double
    }

    public struct Summary: Equatable, Sendable {
        /// Every charge found, oldest first.
        public let charges: [Charge]
        /// Where the current run down began: the end of the last charge, or the first reading held.
        public let runStartTs: Int
        public let runStartPct: Double
        /// Percent a day over the current run. Nil until the run is six hours long and has dropped at all.
        public let perDay: Double?
        public var lastCharge: Charge? { charges.last }
    }

    /// A charge must add at least this much in total to count; smaller rises are the gauge settling.
    static let minimumCharge = 4.0
    /// A charge is over once the level has fallen this far below its peak.
    static let fallAfterCharge = 1.0

    /// LOCAL PATCH 193: a charge is a climb of `minimumCharge` or more in total, however small its steps.
    /// It was "a rise of 1.5 % between two readings", and on the charger the strap reports every 30 seconds,
    /// 0.6 % a time (29 Nov 2026: 9.4 % to 99.1 % in 171 readings), so that charge was never found: the page
    /// said "No charge recorded yet" under a chart of it, and gave the use per day and the days left over
    /// both runs as if they were one (2.4 % a day and 25 days, where the strap was using 8).
    public static func summary(samples: [(ts: Int, soc: Double)]) -> Summary? {
        guard let first = samples.first, let last = samples.last else { return nil }
        var charges: [Charge] = []
        var low = first, peak = first
        // The first reading above `low`, and one a few percent on: the pace of the climb, for when it began.
        var firstUp: (ts: Int, soc: Double)?, paced: (ts: Int, soc: Double)?
        func close() {
            guard peak.soc - low.soc >= minimumCharge else { return }
            var start = low.ts
            // The reading before a charge can be hours old (the strap was out of reach): the climb's own pace
            // says when it left that level.
            if let firstUp, let paced, paced.ts > firstUp.ts, paced.soc > firstUp.soc {
                let perSecond = (paced.soc - firstUp.soc) / Double(paced.ts - firstUp.ts)
                start = max(low.ts, firstUp.ts - Int((firstUp.soc - low.soc) / perSecond))
            }
            charges.append(Charge(startTs: start, endTs: peak.ts, fromPct: low.soc, toPct: peak.soc))
        }
        var previous = first
        for current in samples.dropFirst() {
            defer { previous = current }
            if current.soc > peak.soc {
                peak = current
                if firstUp == nil { firstUp = current } else if paced == nil, let up = firstUp, current.soc >= up.soc + 3 { paced = current }
                continue
            }
            let climbed = peak.soc - low.soc >= minimumCharge
            // A climb that counts ends when the level has come down from its peak; one that does not yet
            // count is dropped at the first step down, so a wobble never becomes the start of a charge.
            if climbed ? peak.soc - current.soc >= fallAfterCharge : current.soc < previous.soc {
                if climbed { close() }
                low = current; peak = current; firstUp = nil; paced = nil
            }
        }
        close()   // still on the charger, or just off it, at the last reading
        let runStart = charges.last.map { (ts: $0.endTs, soc: $0.toPct) } ?? (ts: first.ts, soc: first.soc)
        let hours = Double(last.ts - runStart.ts) / 3600
        let dropped = runStart.soc - last.soc
        let perDay = hours >= 6 && dropped > 0 ? dropped / hours * 24 : nil
        return Summary(charges: charges, runStartTs: runStart.ts, runStartPct: runStart.soc, perDay: perDay)
    }

    /// LOCAL PATCH 169: the strap's drain is not a straight line. A straight line from `BatteryEstimator`
    /// therefore promised 10-19 h too much near the end, and its 24 h "recharge tonight" alert would have come
    /// at about 9 %. Below `tailFrom` the rate is taken `tailFactor` times faster.
    public static let tailFrom = 20.0
    public static let tailFactor = 2.3

    /// Hours until the charge reaches `target` %, from the estimator's straight-line time to 0 % at
    /// `currentSoc`, with the drain below `tailFrom` taken `tailFactor` times faster. 0 at or below `target`.
    public static func hoursUntil(_ target: Double, remainingHours: Double, currentSoc: Double) -> Double {
        guard currentSoc > target, remainingHours > 0, currentSoc > 0 else { return 0 }
        let rate = currentSoc / remainingHours   // % an hour on the straight line
        let above = max(0, currentSoc - max(target, tailFrom))
        let below = max(0, min(currentSoc, tailFrom) - target)
        return above / rate + below / (rate * tailFactor)
    }

    /// The one figure every "time left" readout and battery alert uses: hours until the strap stops
    /// recording (`BatteryEstimator.cutoffSocPct`, 10 %), with the faster drain below 20 %.
    public static func hoursLeft(remainingHours: Double, currentSoc: Double) -> Double {
        hoursUntil(BatteryEstimator.cutoffSocPct, remainingHours: remainingHours, currentSoc: currentSoc)
    }

    public static func hoursLeft(_ estimate: BatteryEstimator.Estimate) -> Double {
        hoursLeft(remainingHours: estimate.remainingHours, currentSoc: estimate.currentSoc)
    }

    public static func hoursToCharge(_ estimate: BatteryEstimator.Estimate) -> Double {
        hoursUntil(tailFrom, remainingHours: estimate.remainingHours, currentSoc: estimate.currentSoc)
    }

    /// The charge at `ts`, on the straight line between the readings either side. Nil outside the readings.
    public static func level(at ts: Int, samples: [(ts: Int, soc: Double)]) -> Double? {
        guard let first = samples.first, let last = samples.last, ts >= first.ts, ts <= last.ts else { return nil }
        guard let after = samples.firstIndex(where: { $0.ts >= ts }) else { return nil }
        if after == 0 || samples[after].ts == ts { return samples[after].soc }
        let a = samples[after - 1], b = samples[after]
        let share = Double(ts - a.ts) / Double(b.ts - a.ts)
        return a.soc + (b.soc - a.soc) * share
    }

    /// Percent used between two times. Nil when either end lies outside the readings, or it charged meanwhile.
    public static func used(from: Int, to: Int, samples: [(ts: Int, soc: Double)]) -> Double? {
        guard let a = level(at: from, samples: samples), let b = level(at: to, samples: samples), a >= b else { return nil }
        return a - b
    }
}
