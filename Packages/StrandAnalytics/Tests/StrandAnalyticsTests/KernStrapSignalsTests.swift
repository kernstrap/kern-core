import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH 124–126: the beat-confidence, SpO2 and strap-fit rules.
final class KernStrapSignalsTests: XCTestCase {
    private func rr(_ ts: Int, _ ms: Int) -> RRInterval { RRInterval(ts: ts, rrMs: ms) }

    func testBeatsFromLowConfidenceOrMovingSecondsAreDropped() {
        let aux = [V18AuxSample(ts: 1, cardiacFlags: 0, cardiacStatus: 255),
                   V18AuxSample(ts: 2, cardiacFlags: 0, cardiacStatus: 191),
                   V18AuxSample(ts: 3, cardiacFlags: 33, cardiacStatus: 255),
                   V18AuxSample(ts: 4, cardiacFlags: 32, cardiacStatus: 192)]
        let beats = [rr(1, 900), rr(2, 910), rr(3, 920), rr(4, 930), rr(5, 940)]
        XCTAssertEqual(KernBeatConfidence.filter(beats, aux: aux).map(\.ts), [1, 4, 5])
    }

    func testNoAuxKeepsEveryBeat() {
        let beats = [rr(1, 900), rr(2, 910)]
        XCTAssertEqual(KernBeatConfidence.filter(beats, aux: []), beats)
        XCTAssertTrue(KernBeatConfidence.trusted(status: nil, flags: nil))
    }

    func testSpO2UsesWindowMeansAndSkipsStatusCodes() {
        var aux: [V18AuxSample] = []
        // Window 1 at 1000: two status codes, then 30 s at 97.
        aux.append(V18AuxSample(ts: 1000, auxByte82: 8)); aux.append(V18AuxSample(ts: 1001, auxByte82: 160))
        for t in 1002..<1030 { aux.append(V18AuxSample(ts: t, auxByte82: 97)) }
        for t in 1030..<2200 { aux.append(V18AuxSample(ts: t, auxByte82: 0)) }
        // Window 2 at 2200: 93 with one single-second 72 that must not become the lowest on its own.
        aux.append(V18AuxSample(ts: 2200, auxByte82: 72))
        for t in 2201..<2230 { aux.append(V18AuxSample(ts: t, auxByte82: 93)) }
        // A window with too few readings is ignored.
        for t in 4000..<4003 { aux.append(V18AuxSample(ts: t, auxByte82: 80)) }
        let s = KernNightSpO2.summary(aux, from: 0, to: 5000)
        XCTAssertEqual(s?.windows, 2)
        XCTAssertEqual(s!.lowest, (72 + 93 * 29) / 30.0, accuracy: 0.001)
        XCTAssertGreaterThan(s!.lowest, 92)
        XCTAssertEqual(s!.average, Double(97 * 28 + 72 + 93 * 29) / 58, accuracy: 0.001)
    }

    func testSpO2NilWithoutReadings() {
        XCTAssertNil(KernNightSpO2.summary([V18AuxSample(ts: 1, auxByte82: 0)], from: 0, to: 10))
        XCTAssertNil(KernNightSpO2.summary([V18AuxSample(ts: 1, auxByte82: 8)], from: 0, to: 10))
    }

    func testStrapFitFlagsFrequentResetsOrEdgeTime() {
        func night(resets: Int, edgeEvery: Int?) -> [V18AuxSample] {
            let n = 4 * 3_600
            return (0..<n).map { t in
                let word = 2720 + 16 * ((t * resets) / n)
                let base = edgeEvery.map { t % $0 == 0 ? 255 : 170 } ?? 170
                return V18AuxSample(ts: t, statusWord: word, opticalBaselineA: base, opticalBaselineB: 190)
            }
        }
        let quiet = KernStrapFit.night(night(resets: 2, edgeEvery: nil), from: 0, to: 99_999)!
        XCTAssertEqual(quiet.resetsPerHour, 0.5, accuracy: 0.3)
        XCTAssertFalse(quiet.loose)
        XCTAssertTrue(KernStrapFit.night(night(resets: 12, edgeEvery: nil), from: 0, to: 99_999)!.loose)
        let edgy = KernStrapFit.night(night(resets: 1, edgeEvery: 5), from: 0, to: 99_999)!
        XCTAssertEqual(edgy.edgeShare, 0.2, accuracy: 0.01)
        XCTAssertTrue(edgy.loose)
        XCTAssertNil(KernStrapFit.night(Array(night(resets: 1, edgeEvery: nil).prefix(100)), from: 0, to: 99_999))
    }
}
