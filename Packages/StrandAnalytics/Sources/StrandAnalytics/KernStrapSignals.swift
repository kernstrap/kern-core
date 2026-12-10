import Foundation
import WhoopProtocol

// One strap, no reference device: each rule is a pattern from that week, kept narrow so a wrong reading costs
// little.

/// Patch 124: beats from seconds the strap itself did not trust are left out of HRV.
///
/// `cardiacStatus@40` reads as a per-second beat confidence (255 = best): the share of bad R-R intervals was
/// 5 % at 255, 15–24 % at 192–254 and 39 % or more below 192. `cardiacFlags@33` bit 0 marks movement
/// (46 % bad R-R set, 5 % clear). A second with no aux row (a WHOOP 4.0, older history) keeps its beats.
public enum KernBeatConfidence {
    /// Confidence below this drops the second's beats.
    public static let minimumStatus = 192

    public static func trusted(status: Int?, flags: Int?) -> Bool {
        if let status, status < minimumStatus { return false }
        if let flags, flags & 1 == 1 { return false }
        return true
    }

    /// The seconds whose beats are dropped.
    public static func distrustedSeconds(_ aux: [V18AuxSample]) -> Set<Int> {
        var out = Set<Int>()
        for a in aux where !trusted(status: a.cardiacStatus, flags: a.cardiacFlags) { out.insert(a.ts) }
        return out
    }

    /// `rr` without the beats of distrusted seconds, order kept.
    public static func filter(_ rr: [RRInterval], aux: [V18AuxSample]) -> [RRInterval] {
        let drop = distrustedSeconds(aux)
        guard !drop.isEmpty else { return rr }
        return rr.filter { !drop.contains($0.ts) }
    }
}

/// Patch 125: the strap's own SpO2 readings for a night.
///
/// `@82` is nonzero only in 30 s windows every 20 min, mostly during sleep, while LED slots 1 and 2 are
/// reconfigured. Values 70–100 are the reading; anything else in a window is a status code.
public enum KernNightSpO2 {
    public struct Summary: Equatable, Sendable {
        /// Mean over every in-band second in the night.
        public let average: Double
        /// The lowest window mean: one 30 s measurement, not a single second.
        public let lowest: Double
        public let windows: Int
    }

    /// In-band seconds a window needs before its mean counts.
    public static let minimumReadings = 5
    /// A pause longer than this ends a window.
    public static let windowGap = 3

    public static func summary(_ aux: [V18AuxSample], from: Int, to: Int) -> Summary? {
        var means: [Double] = []
        var all: [Int] = []
        var current: [Int] = []
        var lastTs: Int?
        func close() {
            if current.count >= minimumReadings {
                means.append(Double(current.reduce(0, +)) / Double(current.count))
                all += current
            }
            current = []
        }
        for a in aux.sorted(by: { $0.ts < $1.ts }) where a.ts >= from && a.ts <= to {
            guard let v = a.auxByte82, v > 0 else { continue }
            if let lastTs, a.ts - lastTs > windowGap { close() }
            lastTs = a.ts
            if (70...100).contains(v) { current.append(v) }
        }
        close()
        guard !means.isEmpty, let lowest = means.min() else { return nil }
        return Summary(average: Double(all.reduce(0, +)) / Double(all.count), lowest: lowest, windows: means.count)
    }
}

/// Patch 126: whether the strap sat loose for a night.
///
/// The strap re-sets its main LED (`statusWord@75`) when the optical level (`@106`/`@107`) runs to the edge
/// of its range.
public enum KernStrapFit {
    public struct Night: Equatable, Sendable {
        public let resetsPerHour: Double
        public let edgeShare: Double
        public var loose: Bool { resetsPerHour >= KernStrapFit.resetsPerHourLimit || edgeShare >= KernStrapFit.edgeShareLimit }
    }

    public static let resetsPerHourLimit = 2.0
    public static let edgeShareLimit = 0.15
    /// Seconds of aux data a night needs before it is judged.
    public static let minimumSeconds = 2 * 3_600

    static func atEdge(_ v: Int?) -> Bool { v.map { $0 <= 5 || $0 >= 250 } ?? false }

    public static func night(_ aux: [V18AuxSample], from: Int, to: Int) -> Night? {
        let rows = aux.filter { $0.ts >= from && $0.ts <= to }.sorted { $0.ts < $1.ts }
        guard rows.count >= minimumSeconds else { return nil }
        var resets = 0, edge = 0
        var last: Int?
        for r in rows {
            if let w = r.statusWord {
                if let last, last != w { resets += 1 }
                last = w
            }
            if atEdge(r.opticalBaselineA) || atEdge(r.opticalBaselineB) { edge += 1 }
        }
        let hours = Double(rows.count) / 3_600
        return Night(resetsPerHour: Double(resets) / hours, edgeShare: Double(edge) / Double(rows.count))
    }
}
