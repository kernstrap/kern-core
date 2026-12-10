import Foundation

// LOCAL PATCH 171 (not upstream): where a VO₂max sits among people of the same age and sex.
//
// Adopted from datPascal/Loopr @ 43071a5 (MIT License, Copyright (c) 2026 Loopr contributors;
// AnalyticsKit/Vitals/CardioFitness.swift, `CardioFitnessLevelTable.friend2015`):
// the FRIEND registry's treadmill percentiles, Kaminsky, Arena & Myers 2015, Mayo Clin Proc 90(11):1515, table 3
// (PMC4919021). Loopr cuts the gauge at the 10th, 25th, 50th and 75th percentiles; the percentile estimate between
// those points is Kern's (linear between the published ones).
public enum KernFitnessNorms {
    public struct Row: Equatable, Sendable {
        public let ageLower: Int, ageUpper: Int
        public let male: Bool
        public let p10: Double, p25: Double, p50: Double, p75: Double
        public var cuts: [Double] { [p10, p25, p50, p75] }
    }

    public static let friend2015: [Row] = [
        Row(ageLower: 20, ageUpper: 29, male: true, p10: 32.1, p25: 40.1, p50: 48.0, p75: 55.2),
        Row(ageLower: 30, ageUpper: 39, male: true, p10: 30.2, p25: 35.9, p50: 42.4, p75: 49.2),
        Row(ageLower: 40, ageUpper: 49, male: true, p10: 26.8, p25: 31.9, p50: 37.8, p75: 45.0),
        Row(ageLower: 50, ageUpper: 59, male: true, p10: 22.8, p25: 27.1, p50: 32.6, p75: 39.7),
        Row(ageLower: 60, ageUpper: 69, male: true, p10: 19.8, p25: 23.7, p50: 28.2, p75: 34.5),
        Row(ageLower: 70, ageUpper: 79, male: true, p10: 17.1, p25: 20.4, p50: 24.4, p75: 30.4),
        Row(ageLower: 20, ageUpper: 29, male: false, p10: 23.9, p25: 30.5, p50: 37.6, p75: 44.7),
        Row(ageLower: 30, ageUpper: 39, male: false, p10: 20.9, p25: 25.3, p50: 30.2, p75: 36.1),
        Row(ageLower: 40, ageUpper: 49, male: false, p10: 18.8, p25: 22.1, p50: 26.7, p75: 32.4),
        Row(ageLower: 50, ageUpper: 59, male: false, p10: 17.3, p25: 19.9, p50: 23.4, p75: 27.6),
        Row(ageLower: 60, ageUpper: 69, male: false, p10: 14.6, p25: 17.2, p50: 20.0, p75: 23.8),
        Row(ageLower: 70, ageUpper: 79, male: false, p10: 13.6, p25: 15.6, p50: 18.3, p75: 20.8),
    ]

    /// The row for an age and sex; nil outside 20 to 79, where FRIEND publishes nothing.
    public static func row(age: Int, male: Bool) -> Row? {
        friend2015.first { $0.male == male && ($0.ageLower...$0.ageUpper).contains(age) }
    }

    /// 0 under the 10th percentile, 1 for 10th–25th, 2 for 25th–50th, 3 for 50th–75th, 4 over the 75th.
    /// A value on a cut belongs to the band above it.
    public static func band(_ value: Double, row: Row) -> Int {
        row.cuts.filter { value >= $0 }.count
    }

    /// The percentile, linear between the published points; nil under the 10th or over the 75th, where the
    /// table gives no second point to interpolate towards.
    public static func percentile(_ value: Double, row: Row) -> Int? {
        let points: [(Double, Double)] = [(row.p10, 10), (row.p25, 25), (row.p50, 50), (row.p75, 75)]
        for i in 0..<(points.count - 1) where value >= points[i].0 && value < points[i + 1].0 {
            let (a, pa) = points[i], (b, pb) = points[i + 1]
            return Int((pa + (value - a) / (b - a) * (pb - pa)).rounded())
        }
        return nil
    }
}
