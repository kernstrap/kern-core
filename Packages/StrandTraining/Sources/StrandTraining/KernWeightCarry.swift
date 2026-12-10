import Foundation

// LOCAL PATCH 224: the logger remembers the weight you last used in an exercise. A routine's sets often carry no
// weight (a new routine, an exercise logged for the first time), and the logger showed 0 kg for the set after a
// 60 kg one, so every set had to be stepped up from nothing and the Lock Screen's "Set done" never appeared.
extension NativeWorkoutEngine {
    /// The weight to start from for the set at `setIndex` when it has none: the latest weight entered earlier
    /// in the same exercise, or nil when no earlier set has one (a bodyweight exercise never gets one).
    public static func carriedWeight(before setIndex: Int, in sets: [NativeWorkoutSet]) -> Double? {
        guard setIndex > 0 else { return nil }
        return sets[..<min(setIndex, sets.count)].last(where: { $0.weightKg != nil })?.weightKg
    }

    /// After the set at `setIndex` is ticked with a weight, the next open set of the exercise that has no
    /// weight gets that weight. Only the next one, so a weight changed on set 2 then flows to set 3, and a set
    /// that already has a weight (planned, or typed) is never overwritten.
    public static func carryWeightForward(from setIndex: Int, in sets: inout [NativeWorkoutSet]) {
        guard sets.indices.contains(setIndex), sets[setIndex].isCompleted,
              let weight = sets[setIndex].weightKg,
              let next = sets.indices.first(where: { $0 > setIndex && !sets[$0].isCompleted }),
              sets[next].weightKg == nil else { return }
        sets[next].weightKg = weight
    }
}
