import XCTest
import WhoopProtocol
@testable import StrandAnalytics

/// LOCAL PATCH 159 tests for `KernSleepEdges`: synthetic nights, one sample a minute.
final class KernSleepEdgesTests: XCTestCase {
    private let t0 = 1_796_086_920   // 1 Dec 2026 02:02 CET, minute-aligned

    /// A night asleep in [sleep, wake): low pulse, still, band asleep; awake around it. `bandWake` lets the
    /// band keep calling the wearer asleep after waking (1 Dec: on the phone, band asleep until 10:22).
    private func inputs(sleep: Int, wake: Int, bandWake: Int? = nil, phone: [(Int, Int)] = [],
                        walk: [(Int, Int)] = []) -> KernSleepEdges.Inputs {
        var hr: [HRSample] = [], grav: [GravitySample] = [], band: [(ts: Int, state: Int)] = [], steps: [StepSample] = []
        var counter = 0
        for t in stride(from: sleep - 4 * 3_600, to: wake + 3 * 3_600, by: 60) {
            let asleep = t >= sleep && t < wake
            let bandAsleep = t >= sleep && t < (bandWake ?? wake)
            // Lying still on the phone: pulse and motion barely above sleep.
            hr.append(HRSample(ts: t, bpm: asleep ? 54 : (bandAsleep ? 57 : 68)))
            grav.append(GravitySample(ts: t, x: 0, y: 0, z: 1, dynAccel: asleep ? 0.006 : (bandAsleep ? 0.0065 : 0.04)))
            band.append((t, bandAsleep ? 2 : 3))
            if walk.contains(where: { t >= $0.0 && t < $0.1 }) { counter += 90 }
            steps.append(StepSample(ts: t, counter: counter))
        }
        return .init(hr: hr, gravity: grav, steps: steps, band: band, phone: phone.map { ($0.0, $0.1) }, alarmFired: [])
    }

    private func session(_ start: Int, _ end: Int) -> SleepSession {
        SleepSession(start: start, end: end, efficiency: 1, stages: [StageSegment(start: start, end: end, stage: "light")],
                     restingHR: 54, avgHRV: 60)
    }

    func testNoModelChangesNothing() {
        let s = [session(t0, t0 + 500 * 60)]
        XCTAssertEqual(KernSleepEdges.apply(s, detected: s, inputs: inputs(sleep: t0, wake: t0 + 500 * 60), model: nil).map(\.end),
                       s.map(\.end))
    }

    func testThePriorFollowsTheRulesOnAPlainNight() {
        let wake = t0 + 480 * 60
        let s = [session(t0, wake)]
        let got = KernSleepEdges.apply(s, detected: [session(t0 - 3_600, wake + 3_600)],
                                       inputs: inputs(sleep: t0, wake: wake), model: KernSleepEdges.prior)
        XCTAssertEqual(got.first?.start, t0)
        XCTAssertEqual(got.first?.end, wake)
    }

    func testAToiletTripWithThePhoneDoesNotEndTheNight() {
        let wake = t0 + 480 * 60, trip = t0 + 180 * 60
        let s = [session(t0, wake)]
        let got = KernSleepEdges.apply(s, detected: s,
                                       inputs: inputs(sleep: t0, wake: wake, phone: [(trip, trip + 1_200)], walk: [(trip, trip + 240)]),
                                       model: KernSleepEdges.prior)
        XCTAssertEqual(got.first?.end, wake)
    }

    /// The learning itself: nights where the wearer was on the phone in bed while the band (and so the rules)
    /// still had them asleep. The prior leaves the end at the rules; after fitting to three such nights the
    /// fourth is ended at the phone.
    func testItLearnsThatThePhoneInBedIsAwake() {
        func night(_ k: Int) -> (rules: Int, woke: Int, inputs: KernSleepEdges.Inputs, start: Int) {
            let start = t0 + k * 86_400, woke = start + (450 + 10 * k) * 60, rules = woke + 32 * 60
            return (rules, woke, inputs(sleep: start, wake: woke, bandWake: rules, phone: [(woke, rules + 1_800)]), start)
        }
        let test = night(3)
        let before = KernSleepEdges.apply([session(test.start, test.rules)], detected: [session(test.start, test.rules)],
                                          inputs: test.inputs, model: KernSleepEdges.prior)
        XCTAssertGreaterThan(before.first!.end, test.woke + 15 * 60, "the prior alone should not know this yet")
        var samples: [KernSleepEdges.Sample] = [], nights: [Int] = []
        for k in 0..<3 {
            let n = night(k)
            let got = KernSleepEdges.samples(night: (n.start, n.rules), lesson: .init(start: nil, end: n.woke), inputs: n.inputs)
            samples += got; nights += Array(repeating: k, count: got.count)
        }
        let learned = KernSleepEdges.fit(samples, nights: nights)
        let after = KernSleepEdges.apply([session(test.start, test.rules)], detected: [session(test.start, test.rules)],
                                         inputs: test.inputs, model: learned)
        XCTAssertLessThanOrEqual(abs(after.first!.end - test.woke), 10 * 60)
        XCTAssertGreaterThan(learned.weights[4], KernSleepEdges.prior.weights[4], "phone weight should rise")
    }

    func testAnEndLaterThanTheRulesUsesDetectedStages() {
        let wake = t0 + 480 * 60, rulesEnd = wake - 40 * 60
        let detected = [SleepSession(start: t0, end: wake + 600, efficiency: 1,
                                     stages: [StageSegment(start: t0, end: wake + 600, stage: "rem")], restingHR: 54, avgHRV: 60)]
        // The rules cut 40 min early; band, pulse and motion all say asleep to `wake`; the rules weight is
        // small, as a fit with lessons like this would leave it.
        let m = KernSleepEdges.Model(bias: 0, weights: [-0.5, -2, 1.5, 1, 2.5, 2, 0.5])
        let got = KernSleepEdges.apply([session(t0, rulesEnd)], detected: detected, inputs: inputs(sleep: t0, wake: wake), model: m)
        XCTAssertLessThanOrEqual(abs(got.first!.end - wake), 5 * 60)
        XCTAssertEqual(got.first?.stages.last?.stage, "rem")
        XCTAssertEqual(got.first?.stages.last?.end, got.first?.end)
    }

    func testLearnedValuesRoundTripAndOffMeansRules() {
        let m = KernSleepEdges.Model(bias: 0.3, weights: [-3, -1, 1, 0.4, 4, 2, 0.2])
        KernSleepEdges.apply(learned: KernSleepEdges.published(m))
        XCTAssertEqual(KernSleepEdges.model, m)
        KernSleepEdges.apply(learned: [KernSleepEdges.onKey: 0])
        XCTAssertNil(KernSleepEdges.model)
        KernSleepEdges.apply(learned: KernSleepEdges.published(.init(bias: 99, weights: [-3, -1, 1, 0.4, 4, 2, 0.2])))
        XCTAssertEqual(KernSleepEdges.model?.bias, 12)
        KernSleepEdges.apply(learned: [:])
        XCTAssertNil(KernSleepEdges.model)
    }
}
