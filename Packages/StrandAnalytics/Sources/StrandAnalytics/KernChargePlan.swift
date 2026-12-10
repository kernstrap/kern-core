import Foundation

// LOCAL PATCH 131 (not upstream): what the morning's Charge decides for the day.
//
// Upstream ties the Effort target to Charge in three steps (`CoupledView.optimalStrainRange`: 14–18 at 67 and
// above, 10–14 from 34, 4–10 below). Kern makes it follow Charge smoothly through the same middles (a Charge of
// 83 still asks for about 16, 50 for about 11.5, 17 for about 7), names the day in words, and pulls tonight's
// bedtime earlier after a run of low mornings. Presentation and planning only: nothing here is stored, so no
// analysis migration (Analysis migration required: no).
public enum KernChargePlan {

    /// Below this a morning counts as low, for the words and for the bedtime.
    public static let lowCharge = 34.0
    /// At and above this the day is a hard-day one.
    public static let highCharge = 67.0
    /// Half the width of the target band on the 0–21 axis.
    public static let halfWidth21 = 2.0

    /// The day's Effort target on the 0–21 axis, or nil without a Charge. Its middle runs from 4.7 at Charge 0
    /// to 18.3 at Charge 100; the band is 4 wide, kept inside 0–21.
    public static func effortTarget21(charge: Double?) -> ClosedRange<Double>? {
        guard let charge, charge.isFinite else { return nil }
        let c = min(100, max(0, charge))
        let middle = 4.7 + 0.136 * c
        let low = max(0, middle - halfWidth21)
        let high = min(21, middle + halfWidth21)
        return low...high
    }

    /// The same target on the stored 0–100 Effort axis (×100/21, as every other Effort readout).
    public static func effortTargetStored(charge: Double?) -> ClosedRange<Double>? {
        guard let t = effortTarget21(charge: charge) else { return nil }
        return (t.lowerBound * 100 / 21)...(t.upperBound * 100 / 21)
    }

    /// The day in a few words.
    public static func advice(charge: Double) -> String {
        if charge < lowCharge { return "keep it easy today" }
        if charge < highCharge { return "a steady day" }
        return "ready for a hard day"
    }

    /// How many minutes earlier tonight's bedtime should be: 20 after two low mornings in a row (the newest
    /// two), 30 after three or more. `charges` holds one entry per calendar day, oldest first, ending today; a
    /// day without a Charge breaks the run.
    public static func bedtimeEarlierMinutes(charges: [Double?]) -> Int {
        var run = 0
        for charge in charges.reversed() {
            guard let charge, charge < lowCharge else { break }
            run += 1
        }
        switch run {
        case ..<2: return 0
        case 2: return 20
        default: return 30
        }
    }
}
