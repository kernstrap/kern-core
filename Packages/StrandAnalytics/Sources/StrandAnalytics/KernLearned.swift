import Foundation

// LOCAL PATCH 69: the few numbers of the sleep rules that are fitted to the wearer instead of fixed.
//
// The server hands the values to the phone with every sync (`KernSync`), and the phone applies them
// here. Every value is clamped to its range, so a bad file cannot push a rule somewhere absurd; a key
// that is missing keeps its default.
public enum KernLearned {
    public struct Key: Sendable {
        public let name: String
        public let fallback: Double
        public let range: ClosedRange<Double>
    }

    /// When sleep starts: how much of a twenty-minute stretch has to be still.
    public static let headQuiet = Key(name: "head.quietFraction", fallback: 0.85, range: 0.70...0.95)
    /// When sleep starts: how far the pulse has to fall for a still stretch to count as sleep.
    public static let headPulseDrop = Key(name: "head.pulseDrop", fallback: 5.0, range: 2.0...10.0)
    /// When sleep ends: how much of a ten-minute stretch has to be still.
    public static let tailQuiet = Key(name: "tail.quietFraction", fallback: 0.80, range: 0.65...0.95)
    /// The largest share of sleep REM may take.
    public static let remCap = Key(name: "stage.remCap", fallback: 0.27, range: 0.15...0.35)

    public static let keys = [headQuiet, headPulseDrop, tailQuiet, remCap]

    /// Sets every key, from `values` where it has one and from the default where it has not.
    public static func apply(_ values: [String: Double]) {
        func value(_ key: Key) -> Double {
            guard let given = values[key.name], given.isFinite else { return key.fallback }
            return min(key.range.upperBound, max(key.range.lowerBound, given))
        }
        QuietWakeHead.windowQuietFraction = value(headQuiet)
        QuietWakeHead.dozePulseDrop = value(headPulseDrop)
        QuietWakeTail.windowQuietFraction = value(tailQuiet)
        SleepStagerV2.remShareCap = value(remCap)
        KernSleepEdges.apply(learned: values)   // LOCAL PATCH 159
    }

    /// What is in force now.
    public static var current: [String: Double] {
        [headQuiet.name: QuietWakeHead.windowQuietFraction, headPulseDrop.name: QuietWakeHead.dozePulseDrop,
         tailQuiet.name: QuietWakeTail.windowQuietFraction, remCap.name: SleepStagerV2.remShareCap ?? remCap.fallback]
            .merging(KernSleepEdges.model.map(KernSleepEdges.published) ?? [KernSleepEdges.onKey: 0]) { a, _ in a }
    }
}
