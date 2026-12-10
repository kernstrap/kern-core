import Foundation

// LOCAL PATCH 172 (not upstream): the week's training minutes, after Loopr's weekly dose (datPascal/Loopr, MIT;
// the idea and the 150 / 20 targets from WHO 2020, Bull et al., Br J Sports Med 54:1451; no code taken).
// Every minute the strap saw counts, not only workouts. A minute is the mean heart rate over that minute, put
// in Kern's own zones (`HRZoneSet`, the one resolver the workout pages use): Zone 2 is zone 2, hard is 4 and 5.
public enum KernWeeklyTraining {
    public static let zone2Target = 150.0
    public static let hardTarget = 20.0

    public struct Week: Equatable, Sendable {
        public let zone2: Double
        public let hard: Double
        /// Days of the week with any heart rate; a day without is unknown, not zero.
        public let daysWithData: Int
    }

    /// `minutes`: one mean bpm per minute (`ts` its start); `dayKey` turns a ts into the local day.
    public static func week(minutes: [(ts: Int, bpm: Double)], zones: HRZoneSet, dayKey: (Int) -> String) -> Week {
        var zone2 = 0.0, hard = 0.0, days = Set<String>()
        for m in minutes where m.bpm > 0 {
            days.insert(dayKey(m.ts))
            switch zones.zoneNumber(forBPM: m.bpm) {
            case 2: zone2 += 1
            case 4, 5: hard += 1
            default: break
            }
        }
        return Week(zone2: zone2, hard: hard, daysWithData: days.count)
    }

    /// What is left of a target per remaining day, today included; nil when it is met or no days remain.
    public static func perDayLeft(done: Double, target: Double, daysLeft: Int) -> Int? {
        guard done < target, daysLeft > 0 else { return nil }
        return Int(((target - done) / Double(daysLeft)).rounded(.up))
    }
}
