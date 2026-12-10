import Foundation

// ActivityRings.swift: LOCAL PATCH (not upstream): the three rings an Apple Watch keeps, from a strap.
//
// Apple's definitions (Apple Watch User Guide, "Track daily activity") and what stands in for each here:
//   • MOVE: active energy burned. The same active figure the Energy page shows.
//   • EXERCISE: every full minute at or above the intensity of a brisk walk. The watch judges that
//     from pulse and motion; here a minute counts when its mean pulse is at or above 40% of the heart
//     rate reserve (resting + 0.4 × (max − resting)), the bottom of moderate intensity (ACSM). Without
//     a resting pulse it is 64% of the maximum, the same band's lower edge on that scale (CDC).
//   • STAND: the hours in which the wearer stood and moved for at least a minute. A wrist strap cannot
//     see posture, so an hour counts when the strap counted at least `standStepsPerHour` steps in it,
//     about half a minute of walking.
// None of this can be written to Apple Health: exercise minutes and stand hours are types only Apple's
// own devices may save. The active energy Kern already writes is what fills the Move ring in Fitness.
public enum ActivityRings {

    public static let standStepsPerHour = 40
    static let reserveFraction = 0.40
    static let maxFraction = 0.64

    public struct Goals: Equatable, Sendable {
        public var moveKcal: Double
        public var exerciseMinutes: Int
        public var standHours: Int
        public init(moveKcal: Double = 400, exerciseMinutes: Int = 30, standHours: Int = 12) {
            self.moveKcal = max(1, moveKcal)
            self.exerciseMinutes = max(1, exerciseMinutes)
            self.standHours = max(1, standHours)
        }
    }

    public struct Result: Equatable, Sendable {
        public let moveKcal: Double
        public let exerciseMinutes: Int
        public let standHours: Int
        /// 24 slots, local hours: true where the hour counted.
        public let stoodInHour: [Bool]
        /// The pulse a minute had to reach to count as exercise.
        public let exerciseBpm: Int
        public let goals: Goals

        public var moveFraction: Double { moveKcal / goals.moveKcal }
        public var exerciseFraction: Double { Double(exerciseMinutes) / Double(goals.exerciseMinutes) }
        public var standFraction: Double { Double(standHours) / Double(goals.standHours) }
        public var closed: Int { [moveFraction, exerciseFraction, standFraction].filter { $0 >= 1 }.count }
    }

    public static func exerciseBpm(maxHr: Int, restingHr: Int?) -> Int {
        if let restingHr, restingHr > 0, restingHr < maxHr {
            return Int((Double(restingHr) + reserveFraction * Double(maxHr - restingHr)).rounded())
        }
        return Int((Double(maxHr) * maxFraction).rounded())
    }

    /// `minuteBpm`: the mean pulse of each minute of the day that has one. `stepsByHour`: 24 slots.
    public static func compute(activeKcal: Double?, minuteBpm: [Double], maxHr: Int, restingHr: Int?,
                               stepsByHour: [Int], goals: Goals = Goals()) -> Result {
        let threshold = exerciseBpm(maxHr: maxHr, restingHr: restingHr)
        let stood = (0..<24).map { $0 < stepsByHour.count && stepsByHour[$0] >= standStepsPerHour }
        return Result(moveKcal: max(0, activeKcal ?? 0),
                      exerciseMinutes: minuteBpm.filter { $0 >= Double(threshold) }.count,
                      standHours: stood.filter { $0 }.count,
                      stoodInHour: stood, exerciseBpm: threshold, goals: goals)
    }
}
