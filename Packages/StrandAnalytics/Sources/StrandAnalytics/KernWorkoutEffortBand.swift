import Foundation

// LOCAL PATCH 201 (not upstream): the band a workout's Effort falls in, read from the STORED value.
//
// A workout row keeps its Effort on the 0–100 axis (`StrainScorer.maxStrain`). Kern's workout page drew
// four bands with edges on WHOOP's 0–21 axis and fed them the stored figure unconverted, so a 23-minute walk
// stored at 25 read "25.1, All out" against edges of 10, 14 and 18, where on the 0–21 axis it is 5.3, light.
// The bands now take the stored value and convert it here, once, so no caller can skip the step again.
// Presentation only: nothing stored changes (Analysis migration required: no).
public enum KernWorkoutEffortBand: Int, CaseIterable, Sendable {
    case light = 1, moderate, hard, allOut

    /// Band edges on WHOOP's 0–21 axis: light below 10, moderate below 14, hard below 18, all out above.
    public static let edges21: [Double] = [10, 14, 18]

    /// A stored 0–100 Effort on the 0–21 axis (×21/100, the inverse of the import's ×100/21).
    public static func on21(stored: Double) -> Double {
        stored * 21.0 / StrainScorer.maxStrain
    }

    /// The band of a STORED (0–100) workout Effort. A non-finite value reads as light.
    public static func band(stored: Double) -> KernWorkoutEffortBand {
        guard stored.isFinite else { return .light }
        let value = on21(stored: stored)
        if value < edges21[0] { return .light }
        if value < edges21[1] { return .moderate }
        if value < edges21[2] { return .hard }
        return .allOut
    }

    /// How many of the four bars the band fills.
    public var bars: Int { rawValue }
}
