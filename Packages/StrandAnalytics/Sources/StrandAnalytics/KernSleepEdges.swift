import Foundation
import WhoopProtocol

// KernSleepEdges.swift: LOCAL PATCH 159 (not upstream): when the night starts and ends, learned from the wearer.
//
// The night chain is a stack of hand-made rules (patches 60 to 157), and most of the wrong mornings came from
// one rule undoing another.
//
// For each minute around the night it estimates the chance the wearer was awake, from:
//   rules   whether the rule chain has the minute inside the night (so with no lessons it follows the rules)
//   band    the strap's own asleep reading over ten minutes
//   motion  movement against the night's own floor
//   pulse   heart rate against the night's resting rate
//   phone   the phone unlocked
//   steps   walking
//   alarm   the strap alarm went off in the last hour
// and picks the start and end that agree best with those chances over the whole window. A few minutes awake
// in the night cost little; ending the night there would call the hours of sleep after it awake, which costs
// far more, so a trip to the toilet does not end a night.
//
// The phone uses learned weights only after the fit showed, night by night on nights it was not fitted to,
// that they place the edges better than the rules (`KernLearned`, key `edge.on`). Until then `model` is nil and
// the chain is unchanged.
public enum KernSleepEdges {

    public static let featureNames = ["rules", "band", "motion", "pulse", "phone", "steps", "alarm"]

    public struct Model: Equatable, Sendable {
        public var bias: Double
        public var weights: [Double]           // one per `featureNames`
        public init(bias: Double, weights: [Double]) { self.bias = bias; self.weights = weights }

        func pAwake(_ x: [Double]) -> Double {
            var z = bias
            for i in 0..<min(x.count, weights.count) { z += weights[i] * x[i] }
            return 1 / (1 + exp(-max(-30, min(30, z))))
        }
    }

    /// Where the fit starts and what it is pulled back toward: close to the rules, with the evidence leaning
    /// the way it plainly leans.
    public static let prior = Model(bias: 0, weights: [-4.0, -1.5, 1.5, 0.5, 2.5, 2.0, 0.5])

    /// The model in force, or nil for the rules alone.
    nonisolated(unsafe) public static var model: Model? = nil

    /// The signals a night is judged on.
    public struct Inputs {
        public var hr: [HRSample]
        public var gravity: [GravitySample]
        public var steps: [StepSample]
        public var band: [(ts: Int, state: Int)]
        public var phone: [(start: Int, end: Int)]
        public var alarmFired: [Int]
        public init(hr: [HRSample], gravity: [GravitySample], steps: [StepSample], band: [(ts: Int, state: Int)],
                    phone: [(start: Int, end: Int)], alarmFired: [Int]) {
            self.hr = hr; self.gravity = gravity; self.steps = steps; self.band = band
            self.phone = phone; self.alarmFired = alarmFired
        }
    }

    static let halfWindow = 5            // minutes either side of a minute
    static let startReach = 120 * 60     // how far the start may move from the rules
    static let endEarlier = 180 * 60, endLater = 60 * 60
    static let minNight = 3 * 3_600
    static let minMove = 3 * 60          // smaller moves are left alone
    static let groupGap = 90 * 60
    static let minPiece = 10 * 60

    // MARK: features

    /// One row of features per minute in [from, to), minute-aligned. `night` is the rule chain's night.
    public static func features(from: Int, to: Int, night: (start: Int, end: Int), inputs: Inputs) -> [[Double]] {
        let m0 = from / 60, m1 = max(m0, to / 60)
        let n = m1 - m0
        guard n > 0 else { return [] }
        func perMinute<T>(_ rows: [T], _ ts: (T) -> Int, _ value: (T) -> Double?) -> (sum: [Double], count: [Double]) {
            var s = [Double](repeating: 0, count: n), c = [Double](repeating: 0, count: n)
            for r in rows {
                let k = ts(r) / 60 - m0
                guard k >= 0, k < n, let v = value(r), v.isFinite else { continue }
                s[k] += v; c[k] += 1
            }
            return (s, c)
        }
        let hr = perMinute(inputs.hr, { $0.ts }) { Double($0.bpm) }
        let motion = perMinute(inputs.gravity, { $0.ts }) { $0.dynAccel }
        let band = perMinute(inputs.band, { $0.ts }) { $0.state == 1 || $0.state == 2 ? 1 : 0 }
        var stepsPerMin = [Double](repeating: 0, count: n)
        let sortedSteps = inputs.steps.sorted { $0.ts < $1.ts }
        for (a, b) in zip(sortedSteps, sortedSteps.dropFirst()) {
            let d = b.counter - a.counter
            let k = b.ts / 60 - m0
            guard d > 0, d < 1_000, b.ts - a.ts <= 120, k >= 0, k < n else { continue }
            stepsPerMin[k] += Double(d)
        }
        var phone = [Double](repeating: 0, count: n)
        for p in inputs.phone {
            var t = max(p.start, m0 * 60)
            while t < min(p.end, m1 * 60) {
                let k = t / 60 - m0, next = min(p.end, (t / 60 + 1) * 60)
                phone[k] = min(1, phone[k] + Double(next - t) / 60)
                t = next
            }
        }
        // The night's own floors, from the minutes inside the rule night.
        let inside = (0..<n).filter { (m0 + $0) * 60 >= night.start && (m0 + $0) * 60 < night.end }
        func percentile(_ v: [Double], _ p: Double) -> Double? {
            guard !v.isEmpty else { return nil }
            let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
        }
        let motionFloor = max(1e-4, percentile(inside.compactMap { motion.count[$0] > 0 ? motion.sum[$0] / motion.count[$0] : nil }, 0.2) ?? 0.01)
        let restHR = percentile(inside.compactMap { hr.count[$0] > 0 ? hr.sum[$0] / hr.count[$0] : nil }, 0.1)
        func windowMean(_ s: [Double], _ c: [Double], _ k: Int) -> Double? {
            var ss = 0.0, cc = 0.0
            for j in max(0, k - halfWindow)...min(n - 1, k + halfWindow) { ss += s[j]; cc += c[j] }
            return cc > 0 ? ss / cc : nil
        }
        func windowAverage(_ v: [Double], _ k: Int) -> Double {
            let lo = max(0, k - halfWindow), hi = min(n - 1, k + halfWindow)
            return v[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
        let alarms = inputs.alarmFired.sorted()
        return (0..<n).map { k in
            let t = (m0 + k) * 60
            let rules = t >= night.start && t < night.end ? 0.5 : -0.5
            let bandX = windowMean(band.sum, band.count, k).map { $0 - 0.5 } ?? 0
            let motionX = windowMean(motion.sum, motion.count, k).map { max(-1, min(2, log10(max(1e-5, $0) / motionFloor))) } ?? 0
            let pulseX = windowMean(hr.sum, hr.count, k).flatMap { v in restHR.map { max(-2, min(4, (v - $0) / 10)) } } ?? 0
            let phoneX = windowAverage(phone, k)
            let stepsX = min(3, windowAverage(stepsPerMin, k) / 40)
            let alarmX: Double = alarms.contains { t >= $0 && t - $0 <= 3_600 } ? 1 : 0
            return [rules, bandX, motionX, pulseX, phoneX, stepsX, alarmX]
        }
    }

    // MARK: edges

    /// The best start and end for a night the rules put at `night`, under `model`.
    public static func edges(night: (start: Int, end: Int), inputs: Inputs, model: Model) -> (start: Int, end: Int)? {
        let from = (night.start - startReach - 1_800) / 60 * 60
        let to = (night.end + endLater + 1_800) / 60 * 60
        let x = features(from: from, to: to, night: night, inputs: inputs)
        guard x.count > 60 else { return nil }
        // cost(S, E) = Σ_{t<S} -log p + Σ_{S≤t<E} -log(1-p) + Σ_{t≥E} -log p, separable with prefix sums.
        var awake = [0.0], asleep = [0.0]
        for row in x {
            let p = min(1 - 1e-6, max(1e-6, model.pAwake(row)))
            awake.append(awake.last! - log(p)); asleep.append(asleep.last! - log(1 - p))
        }
        let m0 = from / 60
        func index(_ ts: Int) -> Int { max(0, min(x.count, ts / 60 - m0)) }
        let sLo = index(night.start - startReach), sHi = index(night.start + startReach)
        let eLo = index(night.end - endEarlier), eHi = index(night.end + endLater)
        let minLen = minNight / 60
        var bestS: (cost: Double, k: Int)? = nil
        var best: (cost: Double, s: Int, e: Int)? = nil
        var nextS = sLo
        for e in eLo...max(eLo, eHi) {
            // Admit every start at least `minNight` before this end.
            while nextS <= min(sHi, e - minLen) {
                let c = awake[nextS] - asleep[nextS]
                if bestS == nil || c < bestS!.cost { bestS = (c, nextS) }
                nextS += 1
            }
            guard let s = bestS else { continue }
            let total = s.cost + asleep[e] - awake[e]
            if best == nil || total < best!.cost { best = (total, s.k, e) }
        }
        guard let b = best else { return nil }
        return ((m0 + b.s) * 60, (m0 + b.e) * 60)
    }

    /// The chain's sessions with the main night's edges moved to `edges`. Stages beyond the rule night come
    /// from the detected session that covers them; the night is not stretched past what detection staged.
    public static func apply(_ sessions: [SleepSession], detected: [SleepSession], inputs: Inputs,
                             model: Model? = KernSleepEdges.model) -> [SleepSession] {
        guard let model else { return sessions }
        let sorted = sessions.sorted { $0.start < $1.start }
        guard let main = sorted.indices.max(by: { sorted[$0].end - sorted[$0].start < sorted[$1].end - sorted[$1].start }),
              sorted[main].end - sorted[main].start >= minNight else { return sessions }
        // The night as the day groups it: pieces less than `groupGap` apart.
        var lo = main, hi = main
        while lo > 0, sorted[lo].start - sorted[lo - 1].end <= groupGap { lo -= 1 }
        while hi + 1 < sorted.count, sorted[hi + 1].start - sorted[hi].end <= groupGap { hi += 1 }
        let night = (start: sorted[lo].start, end: sorted[hi].end)
        guard var cut = edges(night: night, inputs: inputs, model: model) else { return sessions }
        if abs(cut.start - night.start) < minMove { cut.start = night.start }
        if abs(cut.end - night.end) < minMove { cut.end = night.end }
        guard cut != night else { return sessions }
        // Never past what detection staged.
        let cover = detected.filter { $0.end > night.start - startReach && $0.start < night.end + endLater }
        if cut.start < night.start {
            cut.start = max(cut.start, cover.filter { $0.end >= night.start && $0.start <= night.start }.map(\.start).min() ?? night.start)
        }
        if cut.end > night.end {
            cut.end = min(cut.end, cover.filter { $0.start <= night.end && $0.end >= night.end }.map(\.end).max() ?? night.end)
        }
        var out = Array(sorted[..<lo])
        let group = Array(sorted[lo...hi])
        for (i, s) in group.enumerated() {
            var start = max(s.start, cut.start), end = min(s.end, cut.end)
            var stages = s.stages
            if i == 0, cut.start < s.start {
                start = cut.start
                stages = slice(cover, cut.start, s.start) + stages
            }
            if i == group.count - 1, cut.end > s.end {
                end = cut.end
                stages = stages + slice(cover, s.end, cut.end)
            }
            guard end - start >= minPiece else { continue }
            out.append(reshaped(s, start: start, end: end, stages: stages))
        }
        out += sorted[(hi + 1)...]
        return out
    }

    static func slice(_ sessions: [SleepSession], _ from: Int, _ to: Int) -> [StageSegment] {
        sessions.flatMap(\.stages).compactMap { st in
            let a = max(st.start, from), b = min(st.end, to)
            return b > a ? StageSegment(start: a, end: b, stage: st.stage) : nil
        }.sorted { $0.start < $1.start }
    }

    static func reshaped(_ s: SleepSession, start: Int, end: Int, stages: [StageSegment]) -> SleepSession {
        let kept = stages.compactMap { st -> StageSegment? in
            let a = max(st.start, start), b = min(st.end, end)
            return b > a ? StageSegment(start: a, end: b, stage: st.stage) : nil
        }
        let inBed = Double(end - start)
        let awake = kept.filter { $0.stage == "wake" }.reduce(0.0) { $0 + Double($1.end - $1.start) }
        let efficiency = kept.isEmpty || inBed <= 0 ? s.efficiency : max(0, min(1, (inBed - awake) / inBed))
        return SleepSession(start: start, end: end, efficiency: efficiency, stages: kept,
                            restingHR: s.restingHR, avgHRV: s.avgHRV, hrOnly: s.hrOnly)
    }

    // MARK: fitting

    /// One labelled minute: its features and whether the wearer was awake.
    public struct Sample { public let x: [Double]; public let awake: Bool
        public init(x: [Double], awake: Bool) { self.x = x; self.awake = awake } }

    /// What the wearer said about one night: either edge may be unknown.
    public struct Lesson { public let start: Int?; public let end: Int?
        public init(start: Int?, end: Int?) { self.start = start; self.end = end } }

    static let lessonReach = 90 * 60      // minutes either side of a told edge that it labels
    static let lessonBlur = 5 * 60        // and those this close to it, which it does not

    /// The labelled minutes of one night.
    public static func samples(night: (start: Int, end: Int), lesson: Lesson, inputs: Inputs) -> [Sample] {
        let edges = [lesson.start, lesson.end].compactMap { $0 }
        guard let lo = edges.min(), let hi = edges.max() else { return [] }
        let from = (min(lo, night.start) - lessonReach) / 60 * 60, to = (max(hi, night.end) + lessonReach) / 60 * 60
        let x = features(from: from, to: to, night: night, inputs: inputs)
        var out: [Sample] = []
        for (k, row) in x.enumerated() {
            let t = from + k * 60
            if let s = lesson.start, abs(t - s) <= lessonReach, abs(t - s) > lessonBlur,
               lesson.end.map({ t < $0 - lessonBlur }) ?? true {
                out.append(Sample(x: row, awake: t < s))
            } else if let e = lesson.end, abs(t - e) <= lessonReach, abs(t - e) > lessonBlur,
                      lesson.start.map({ t > $0 + lessonBlur }) ?? true {
                out.append(Sample(x: row, awake: t >= e))
            }
        }
        return out
    }

    /// Logistic regression pulled toward `prior` with weight `lambda` (Newton's method). Each night's minutes
    /// count as one night, not as hundreds of separate cases: `nights` gives every sample its night, and a
    /// night's samples share a weight of one.
    public static func fit(_ samples: [Sample], nights: [Int], prior: Model = KernSleepEdges.prior,
                           lambda: Double = 1.0) -> Model {
        let d = featureNames.count + 1
        var w = [prior.bias] + prior.weights
        let center = w
        var perNight: [Int: Double] = [:]
        for k in nights { perNight[k, default: 0] += 1 }
        let sw = nights.map { 1 / (perNight[$0] ?? 1) }
        for _ in 0..<25 {
            var g = [Double](repeating: 0, count: d)
            var h = [[Double]](repeating: [Double](repeating: 0, count: d), count: d)
            for (i, s) in samples.enumerated() {
                let x = [1.0] + s.x
                var z = 0.0
                for j in 0..<d { z += w[j] * x[j] }
                let p = 1 / (1 + exp(-max(-30, min(30, z))))
                let r = (p - (s.awake ? 1 : 0)) * sw[i], q = max(1e-6, p * (1 - p)) * sw[i]
                for j in 0..<d {
                    g[j] += r * x[j]
                    for k in 0..<d { h[j][k] += q * x[j] * x[k] }
                }
            }
            for j in 0..<d { g[j] += lambda * (w[j] - center[j]); h[j][j] += lambda }
            guard let step = solve(h, g) else { break }
            var size = 0.0
            for j in 0..<d { w[j] -= step[j]; size = max(size, abs(step[j])) }
            if size < 1e-6 { break }
        }
        return Model(bias: w[0], weights: Array(w.dropFirst()))
    }

    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, v = b
        let n = v.count
        for c in 0..<n {
            guard let p = (c..<n).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[p][c]) > 1e-12 else { return nil }
            m.swapAt(c, p); v.swapAt(c, p)
            for r in (c + 1)..<n {
                let f = m[r][c] / m[c][c]
                for k in c..<n { m[r][k] -= f * m[c][k] }
                v[r] -= f * v[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for k in (r + 1)..<n { s -= m[r][k] * x[k] }
            x[r] = s / m[r][r]
        }
        return x
    }

    // MARK: the learned values on the phone

    /// The keys the fit publishes (`KernLearned`): `edge.on` (1 to use the model) and one per weight.
    public static let onKey = "edge.on", biasKey = "edge.bias"
    public static func weightKey(_ name: String) -> String { "edge.w." + name }
    static let weightRange = -12.0...12.0

    public static func apply(learned values: [String: Double]) {
        guard (values[onKey] ?? 0) >= 1 else { model = nil; return }
        func clamp(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? min(weightRange.upperBound, max(weightRange.lowerBound, $0)) : nil } }
        var weights: [Double] = []
        for (i, name) in featureNames.enumerated() {
            weights.append(clamp(values[weightKey(name)]) ?? prior.weights[i])
        }
        model = Model(bias: clamp(values[biasKey]) ?? prior.bias, weights: weights)
    }

    public static func published(_ m: Model) -> [String: Double] {
        var out = [onKey: 1.0, biasKey: m.bias]
        for (i, name) in featureNames.enumerated() { out[weightKey(name)] = m.weights[i] }
        return out
    }
}
