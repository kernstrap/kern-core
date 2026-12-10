import WhoopProtocol

// LOCAL PATCH (Kern): a 5/MG lying unworn on a table can keep reporting a plausible heart rate (its optical
// sensor locks onto noise), so the off-wrist backstop's HR-gap proxy never fires and 13 still hours read
// as a long deep sleep. Seen on a tester's second-hand MG on 9 Dec 2026: a "night" from 03:13 to 16:36
// with HR every second, while every skin reading was 13.7–19.6 °C (room temperature).
//
// Skin temperature is the fact the HR stream cannot fake: a worn 5/MG reads about 30–35 °C. Stretches
// well below that count as off the wrist, the same as a WRIST_OFF→WRIST_ON interval.

public enum KernColdSkin {
    /// Below this the strap is not on skin. A worn wrist on a cold night stays above about 28 °C (the
    /// worn gate the skin-temperature mean already uses); 25 leaves room under that.
    public static let wornFloorC = 25.0
    /// A cold stretch shorter than this is ignored (a strap taken off for a shower).
    public static let minSpanSeconds = 20 * 60
    /// Samples further apart than this end a stretch: a gap in the skin stream is not evidence of anything.
    public static let maxGapSeconds = 5 * 60

    /// The off-wrist intervals the skin stream shows, `[start, end)` in unix seconds, oldest first.
    /// 5/MG centidegrees (`raw / 100` = °C); a WHOOP 4.0 stream is on another scale and must not be passed.
    public static func spans(_ skin: [SkinTempSample]) -> [(start: Int, end: Int)] {
        var out: [(start: Int, end: Int)] = []
        var start: Int?
        var last = 0
        func close() {
            if let s = start, last - s >= minSpanSeconds { out.append((start: s, end: last)) }
            start = nil
        }
        for sample in skin.sorted(by: { $0.ts < $1.ts }) {
            let cold = sample.raw > 0 && Double(sample.raw) / 100 < wornFloorC
            if start != nil, sample.ts - last > maxGapSeconds { close() }
            if cold {
                if start == nil { start = sample.ts }
                last = sample.ts
            } else {
                close()
            }
        }
        close()
        return out
    }
}
