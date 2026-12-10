import Foundation

// LOCAL PATCH 173 (not upstream): a planned experiment on one habit, after Loopr's experiments (datPascal/Loopr,
// MIT; the idea of designing the test up front, no code taken).
//
// Nights are keyed by their wake day, the convention the journal and the scores use. Kern decides which nights
// are "on" before they happen, at random within pairs (alternate nights) or blocks (week on, week off), so the
// habit is not only kept on the evenings that were going to be good anyway. The result compares the nights kept
// "on" with the "off" nights and checks the gap by shuffling: how often does a random split of the same nights
// give a gap at least as big? That is a two-sided permutation test, done with a seeded generator so the same
// nights always give the same answer.
public struct KernExperiment: Codable, Equatable, Sendable, Identifiable {
    public enum Design: String, Codable, Sendable { case alternate, blocks }

    public var id: String
    public var name: String
    public var design: Design
    /// Wake days in order, each with whether the evening before was "on".
    public var plan: [Night]
    /// The night for a wake day, if it is in the plan.
    public func night(wakeDay: String) -> Night? { plan.first { $0.wakeDay == wakeDay } }

    /// The local hour and minute of the evening reminder, minutes after midnight; nil for none.
    public var reminderMinute: Int?
    public var startedAt: Double
    public var ended: Bool
    /// "On" nights the wearer said the habit was not kept; left out of the result.
    public var notKept: Set<String> = []

    public struct Night: Codable, Equatable, Sendable {
        public let wakeDay: String
        public let on: Bool
        public init(wakeDay: String, on: Bool) { self.wakeDay = wakeDay; self.on = on }
    }

    public init(id: String, name: String, design: Design, plan: [Night], reminderMinute: Int?, startedAt: Double,
                ended: Bool = false) {
        self.id = id; self.name = name; self.design = design; self.plan = plan
        self.reminderMinute = reminderMinute; self.startedAt = startedAt; self.ended = ended
    }

    public static let minimumEachSide = 5

    /// A small deterministic generator (SplitMix64), so a plan and a shuffle test can be repeated.
    public struct Seeded: RandomNumberGenerator {
        var state: UInt64
        public init(seed: UInt64) { state = seed }
        public mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The on/off plan for `wakeDays` (consecutive, in order). Alternate: each pair of nights gets one on and one
    /// off, which first decided at random. Blocks: runs of `blockLength` nights alternate, the first chosen at random.
    public static func plan(wakeDays: [String], design: Design, blockLength: Int = 7, seed: UInt64) -> [Night] {
        var rng = Seeded(seed: seed)
        switch design {
        case .alternate:
            var out: [Night] = []
            var i = 0
            while i < wakeDays.count {
                let firstOn = Bool.random(using: &rng)
                out.append(Night(wakeDay: wakeDays[i], on: firstOn))
                if i + 1 < wakeDays.count { out.append(Night(wakeDay: wakeDays[i + 1], on: !firstOn)) }
                i += 2
            }
            return out
        case .blocks:
            let firstOn = Bool.random(using: &rng)
            return wakeDays.enumerated().map { index, day in
                Night(wakeDay: day, on: (index / max(1, blockLength)).isMultiple(of: 2) == firstOn)
            }
        }
    }

    public struct Comparison: Equatable, Sendable {
        public let onCount: Int, offCount: Int
        public let onMean: Double, offMean: Double
        /// On minus off.
        public var difference: Double { onMean - offMean }
        /// The share of random splits with a gap at least this big either way.
        public let pValue: Double
    }

    /// Compares `values` (by wake day) on the plan's nights, leaving out the wake days in `notKept` (on nights the
    /// habit was not kept). Nil with fewer than `minimumEachSide` nights on either side.
    public func compare(_ values: [String: Double], shuffles: Int = 2_000) -> Comparison? {
        compare(values, notKept: notKept, shuffles: shuffles)
    }

    public func compare(_ values: [String: Double], notKept: Set<String>, shuffles: Int = 2_000) -> Comparison? {
        var on: [Double] = [], off: [Double] = []
        for night in plan {
            guard let v = values[night.wakeDay] else { continue }
            if night.on {
                if !notKept.contains(night.wakeDay) { on.append(v) }
            } else {
                off.append(v)
            }
        }
        return Self.compare(on: on, off: off, shuffles: shuffles, seed: UInt64(abs(id.hashValueStable)))
    }

    public static func compare(on: [Double], off: [Double], shuffles: Int = 2_000, seed: UInt64 = 1) -> Comparison? {
        guard on.count >= minimumEachSide, off.count >= minimumEachSide else { return nil }
        func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
        let observed = abs(mean(on) - mean(off))
        var all = on + off
        var rng = Seeded(seed: seed)
        var asBig = 0
        for _ in 0..<shuffles {
            all.shuffle(using: &rng)
            let gap = abs(mean(Array(all[..<on.count])) - mean(Array(all[on.count...])))
            if gap >= observed - 1e-9 { asBig += 1 }
        }
        // The observed split counts as one of the splits, so the share is never exactly zero.
        return Comparison(onCount: on.count, offCount: off.count, onMean: mean(on), offMean: mean(off),
                          pValue: Double(asBig + 1) / Double(shuffles + 1))
    }
}

extension String {
    /// FNV-1a over the UTF-8 bytes: stable across launches, unlike `hashValue`.
    var hashValueStable: Int64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        return Int64(bitPattern: h & 0x7FFF_FFFF_FFFF_FFFF)
    }
}
