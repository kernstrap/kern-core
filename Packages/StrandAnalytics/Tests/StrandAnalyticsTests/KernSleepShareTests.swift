import XCTest
import WhoopProtocol
@testable import StrandAnalytics

// LOCAL PATCH 235
final class KernSleepShareTests: XCTestCase {
    func testWindowRunsAnHourEitherSideOfBothNights() {
        let w = KernSleepShare.window(kernStart: 10_030, kernEnd: 40_000, givenStart: nil, givenEnd: 38_000)
        XCTAssertEqual(w.lowerBound, (10_030 - 3_600) / 60 * 60)
        XCTAssertEqual(w.upperBound, 43_600)
        let later = KernSleepShare.window(kernStart: 10_000, kernEnd: 40_000, givenStart: 9_000, givenEnd: 41_000)
        XCTAssertEqual(later.lowerBound, 5_400)
        XCTAssertEqual(later.upperBound, 44_600)
    }

    func testMinutesAverageHeartRateAndCountStepsAndMovement() {
        let window = 0...179
        let hr = [HRSample(ts: 0, bpm: 60), HRSample(ts: 30, bpm: 70), HRSample(ts: 61, bpm: 50), HRSample(ts: 500, bpm: 99)]
        let gravity = [GravitySample(ts: 60, x: 0, y: 0, z: 1, unit: "g"), GravitySample(ts: 61, x: 0, y: 0.3, z: 1, unit: "g"),
                       GravitySample(ts: 62, x: 0, y: 0.3, z: 1, unit: "g")]
        let steps = [StepSample(ts: 100, counter: 10), StepSample(ts: 150, counter: 25), StepSample(ts: 170, counter: 5)]
        let m = KernSleepShare.minutes(window: window, hr: hr, gravity: gravity, steps: steps)
        XCTAssertEqual(m.count, 3)
        XCTAssertEqual(m[0].hr, 65)
        XCTAssertNil(m[0].motion)
        XCTAssertEqual(m[1].hr, 50)
        XCTAssertEqual(m[1].motion ?? -1, 0.15, accuracy: 0.0001)
        XCTAssertEqual(m[2].steps, 15, "a counter that goes back is a reset, not steps")
        XCTAssertNil(m[2].hr)
    }

    func testUnlocksPairWithTheNextLock() {
        let u = KernSleepShare.unlocks(unlocked: [100, 500], locked: [50, 160])
        XCTAssertEqual(u, [.init(unlocked: 100, locked: 160), .init(unlocked: 500, locked: nil)])
    }

    func testPackageCarriesTheNightAndNothingThatNamesTheWearer() throws {
        let window = KernSleepShare.window(kernStart: 10_000, kernEnd: 40_000, givenStart: nil, givenEnd: 38_000)
        let data = try XCTUnwrap(KernSleepShare.package(
            shareId: "abc12345", kernStart: 10_000, kernEnd: 40_000, givenStart: nil, givenEnd: 38_000, answer: .woke,
            tags: ["Alcohol"], stages: [.init(start: 10_000, end: 12_000, stage: "light")], window: window,
            minutes: [.init(t: 0, hr: 60, motion: nil, steps: 0)], unlocks: [.init(unlocked: 20_000, locked: 20_300)],
            utcOffsetSeconds: 3_600, appVersion: "13.0.0", strap: "Gen 5", firmware: "50.44.1.0"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["schema"] as? String, KernSleepShare.schema)
        let night = try XCTUnwrap(root["night"] as? [String: Any])
        XCTAssertEqual(night["answer"] as? String, "woke")
        XCTAssertEqual(night["given_end"] as? Int, 38_000)
        XCTAssertNil(night["given_start"])
        let rows = try XCTUnwrap((root["minutes"] as? [String: Any])?["rows"] as? [[Any]])
        XCTAssertTrue(rows[0][2] is NSNull)
        func keys(_ value: Any) -> [String] {
            if let d = value as? [String: Any] { return d.keys + d.values.flatMap(keys) }
            if let a = value as? [Any] { return a.flatMap(keys) }
            return []
        }
        XCTAssertTrue(Set(keys(root)).isDisjoint(with: KernSleepShare.forbiddenKeys))
        XCTAssertEqual(data, KernSleepShare.package(
            shareId: "abc12345", kernStart: 10_000, kernEnd: 40_000, givenStart: nil, givenEnd: 38_000, answer: .woke,
            tags: ["Alcohol"], stages: [.init(start: 10_000, end: 12_000, stage: "light")], window: window,
            minutes: [.init(t: 0, hr: 60, motion: nil, steps: 0)], unlocks: [.init(unlocked: 20_000, locked: 20_300)],
            utcOffsetSeconds: 3_600, appVersion: "13.0.0", strap: "Gen 5", firmware: "50.44.1.0"), "the same night packs the same")
    }
}
