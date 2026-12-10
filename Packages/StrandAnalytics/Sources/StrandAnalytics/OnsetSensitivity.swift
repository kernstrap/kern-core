import Foundation
import WhoopProtocol

// OnsetSensitivity.swift: LOCAL PATCH (Kern 1.1.3): how hard a stir has to be, early in the night, to count as
// still being awake.
//
// `QuietWakeHead` starts sleep at the first twenty still minutes that hold no LARGE MOVEMENT, a minute whose
// motion is at least a multiple of the night's own floor. Ten times suits a still sleeper. A restless one
// turns that hard while already asleep, so the night starts at the last such turn instead: the two-strap
// night of 9–10 Dec 2026 started 24 minutes apart on the two wrists because one turn measured 66 mg on one
// wrist and 47 mg on the other, either side of a 62 mg line. No single multiple suits everyone (15× fixes
// that night and loses the doze of 22 Nov), so the wearer picks theirs, and `OnsetCalibration` can suggest one
// from their own nights.
public enum OnsetSensitivity {
    public static let defaultMultiple = 10.0
    public static let range: ClosedRange<Double> = 6.0...25.0

    public struct Preset: Sendable, Equatable {
        public let name: String
        public let detail: String
        public let multiple: Double
    }

    public static let presets: [Preset] = [
        Preset(name: "Still", detail: "Small stirs already count as awake", multiple: 7),
        Preset(name: "Normal", detail: "Kern's default", multiple: defaultMultiple),
        Preset(name: "Restless", detail: "You turn over a lot while falling asleep", multiple: 15),
        Preset(name: "Very restless", detail: "Only big movements count as awake", multiple: 20),
    ]

    /// The preset with exactly this multiple, or nil for a value set by hand.
    public static func preset(for multiple: Double) -> Preset? {
        presets.first { abs($0.multiple - multiple) < 0.01 }
    }

    public static func clamped(_ multiple: Double?) -> Double {
        guard let multiple, multiple.isFinite else { return defaultMultiple }
        return min(range.upperBound, max(range.lowerBound, multiple))
    }

    /// Puts the wearer's value in force for every night staged from now on (nil = the default).
    public static func apply(_ multiple: Double?) {
        QuietWakeHead.largeMovementFloorMultiple = clamped(multiple)
    }

    public static var current: Double { QuietWakeHead.largeMovementFloorMultiple }
}

// THE TEST ("Find my setting"). Tinkering by hand takes weeks: each setting shows only on the next night. So
// Kern replays the wearer's recent nights at every candidate setting at once. On most nights every setting
// gives the same start; only the nights where they disagree say anything, and only the wearer knows which
// start was right. So the test lists those nights with the starts the settings give, the wearer picks the one
// they remember (or skips), and the setting that agrees with the most answers is suggested, the one nearest
// to what is in force when several tie. A night already answered (the morning question, a corrected night) is
// answered for them. The pulse is no referee: on the wearer's own nights it settled at 04:31 on 21 Nov (asleep
// 04:50) and at 06:06 on 10 Dec (asleep 05:46), so it is shown as a hint and never scored.
public enum OnsetCalibration {
    public static let candidates: [Double] = [6, 7, 8, 10, 12, 15, 20, 25]
    /// Fewer nights than this and the test says it needs more (its answer would rest on one or two nights).
    public static let minimumNights = 10
    /// Recalculate re-scores 21 days, so the test looks no further back than a new setting would reach.
    public static let maximumNights = 21
    /// Two starts closer than this are the same answer.
    public static let sameStartSeconds = 3 * 60
    /// A time told earlier counts for the start nearest it, if that start is this close.
    public static let answerToleranceSeconds = 10 * 60
    /// Minutes of motion kept per night for the picture.
    public static let pictureMinutes = 90

    public struct Night: Sendable {
        public let session: SleepSession
        public let gravity: [GravitySample]
        public let hr: [HRSample]
        /// When the wearer said they fell asleep, if they ever did for this night.
        public let answer: Int?
        public init(session: SleepSession, gravity: [GravitySample], hr: [HRSample], answer: Int? = nil) {
            self.session = session; self.gravity = gravity; self.hr = hr; self.answer = answer
        }
    }

    /// One start the settings give, and the settings that give it.
    public struct Option: Sendable, Equatable {
        public let start: Int
        public let multiples: [Double]
    }

    public struct NightResult: Sendable, Equatable {
        public let inBed: Int
        public let end: Int
        /// Earliest start first. One option: every setting agrees and the night says nothing.
        public let options: [Option]
        /// Mean motion per minute from going to bed (mg), nil where too thin to read; and the night's floor.
        public let motion: [Double?]
        public let floor: Double?
        public let recordedAnswer: Int?
        public var disputed: Bool { options.count > 1 }

        public func start(at multiple: Double) -> Int? {
            options.first { $0.multiples.contains(multiple) }?.start
        }
    }

    public static func replay(_ night: Night) -> NightResult {
        var options: [Option] = []
        for multiple in candidates {
            let trimmed = QuietWakeHead.trim(night.session, gravity: night.gravity, hr: night.hr, largeMultiple: multiple)
            let start = trimmed.stages.first { $0.stage != "wake" }?.start ?? trimmed.start
            if let index = options.firstIndex(where: { abs($0.start - start) <= sameStartSeconds }) {
                options[index] = Option(start: options[index].start, multiples: options[index].multiples + [multiple])
            } else {
                options.append(Option(start: start, multiples: [multiple]))
            }
        }
        let motion = QuietWakeHead.Motion(night.session, gravity: night.gravity)
        return NightResult(inBed: night.session.start, end: night.session.end,
                           options: options.sorted { $0.start < $1.start },
                           motion: Array((motion?.means ?? []).prefix(pictureMinutes)), floor: motion?.floor,
                           recordedAnswer: night.answer)
    }

    public struct Recommendation: Sendable, Equatable {
        /// nil until at least one disputed night is answered.
        public let multiple: Double?
        /// Answered disputed nights, and how many of them the suggestion gets right.
        public let answered: Int
        public let agreeing: Int
        /// Every candidate's count of agreeing answers, for the "how each setting did" list.
        public let scores: [Double: Int]
    }

    /// `answers`: night (by `inBed`) → when the wearer says they fell asleep. Recorded answers count unless the
    /// wearer gave a new one for that night.
    public static func recommend(_ results: [NightResult], answers: [Int: Int], current: Double) -> Recommendation {
        var scores = Dictionary(uniqueKeysWithValues: candidates.map { ($0, 0) })
        var answered = 0
        for night in results where night.disputed {
            guard let answer = answers[night.inBed] ?? night.recordedAnswer else { continue }
            answered += 1
            // The answer is one of the night's starts (a button), or a time told earlier: the start nearest it.
            guard let picked = night.options.min(by: { abs($0.start - answer) < abs($1.start - answer) }),
                  abs(picked.start - answer) <= answerToleranceSeconds else { continue }
            for multiple in picked.multiples { scores[multiple, default: 0] += 1 }
        }
        guard answered > 0, let top = scores.values.max(), top > 0 else {
            return Recommendation(multiple: nil, answered: answered, agreeing: 0, scores: scores)
        }
        // Of the settings that do best, the one that moves least from what is in force now.
        let best = candidates.filter { scores[$0] == top }
            .min { abs(log($0 / current)) < abs(log($1 / current)) }
        return Recommendation(multiple: best, answered: answered, agreeing: top, scores: scores)
    }
}
