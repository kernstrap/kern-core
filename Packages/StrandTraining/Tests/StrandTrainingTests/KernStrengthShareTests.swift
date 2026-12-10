import XCTest
@testable import StrandTraining

/// LOCAL PATCH 227: a shared strength workout carries motion and set ticks, and nothing that dates or names it.
final class KernStrengthShareTests: XCTestCase {
    private let start: Int64 = 1_796_642_616
    private func seconds(_ n: Int, gapAt gap: Int? = nil) -> [KernStrengthShare.Second] {
        (0..<n).map { i in
            let ts = start + Int64(i) + (gap.map { i >= $0 ? 5 : 0 } ?? 0)
            return .init(ts: ts, columns: (0..<600).map { Int16(truncatingIfNeeded: $0 - 300 + i) })
        }
    }
    private let ticks = [
        KernStrengthShare.Tick(atMs: 1_796_642_646_500, exerciseIndex: 0, exerciseId: "bench", setIndex: 0,
                               reps: 8, weightKg: 60, completed: true),
        KernStrengthShare.Tick(atMs: 1_796_642_676_000, exerciseIndex: 1, exerciseId: "custom-9", setIndex: 0,
                               reps: nil, weightKg: nil, completed: true),
    ]

    private func make(_ s: [KernStrengthShare.Second]) -> Data? {
        KernStrengthShare.package(shareId: "a1b2c3d4-0000", seconds: s, ticks: ticks,
                                  exerciseTitles: ["bench": "Bench Press"], day: "2026-12-07",
                                  appVersion: "13.0.0", firmware: "50.44.1.0")
    }

    func testTimesAreSecondsFromTheFirstMotionSecond() throws {
        let read = try XCTUnwrap(make(seconds(40, gapAt: 20)).flatMap(KernStrengthShare.read))
        XCTAssertEqual(read.seconds, 40)
        XCTAssertEqual(read.offsets.first, 0)
        XCTAssertEqual(read.offsets[20], 25, "a gap in the motion stays a gap")
        let sets = try XCTUnwrap(read.header["sets"] as? [[String: Any]])
        XCTAssertEqual(sets.first?["t"] as? Double, 30.5)
        XCTAssertEqual(sets.first?["reps"] as? Int, 8)
        XCTAssertEqual(sets.first?["kg"] as? Double, 60)
        XCTAssertNil(sets.last?["reps"], "an empty value is left out, not sent as 0")
        let exercises = try XCTUnwrap(read.header["exercises"] as? [[String: Any]])
        XCTAssertEqual(exercises.map { $0["title"] as? String }, ["Bench Press", "custom-9"])
        XCTAssertEqual(read.header["span_s"] as? Int, 45)
    }

    func testNothingThatIdentifiesOrDatesTheWorkoutIsInIt() throws {
        let read = try XCTUnwrap(make(seconds(5)).flatMap(KernStrengthShare.read))
        let keys = KernStrengthShare.allKeys(read.header)
        XCTAssertTrue(keys.isDisjoint(with: KernStrengthShare.forbiddenKeys), "\(keys.intersection(KernStrengthShare.forbiddenKeys))")
        let text = String(decoding: try JSONSerialization.data(withJSONObject: read.header), as: UTF8.self)
        XCTAssertFalse(text.contains("1796642"), "no unix time anywhere in the header")
    }

    func testValuesSurviveAndBadSecondsAreDropped() throws {
        var s = seconds(3)
        s.append(.init(ts: start + 10, columns: [1, 2, 3]))   // short: dropped
        s.append(s[0])                                          // duplicate second: kept once
        let data = try XCTUnwrap(make(s))
        let read = try XCTUnwrap(KernStrengthShare.read(data))
        XCTAssertEqual(read.offsets, [0, 1, 2])
        let headLen = Int(data[8]) << 24 | Int(data[9]) << 16 | Int(data[10]) << 8 | Int(data[11])
        let firstValue = Int16(bitPattern: UInt16(data[12 + headLen + 4]) | UInt16(data[12 + headLen + 5]) << 8)
        XCTAssertEqual(firstValue, -300)
    }

    func testNoMotionNoPackage() {
        XCTAssertNil(make([]))
    }
}
