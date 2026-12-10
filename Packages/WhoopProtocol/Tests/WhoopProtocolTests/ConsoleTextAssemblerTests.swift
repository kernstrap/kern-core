import XCTest
@testable import WhoopProtocol

// LOCAL PATCH 178: the console line assembler, on the chunk texts of the real records in
// Whoop5ConsoleLogsTests (sequences 172, 173, 174).
final class ConsoleTextAssemblerTests: XCTestCase {
    func testRealChunksJoinIntoWholeLines() {
        var a = ConsoleTextAssembler()
        XCTAssertEqual(a.add("146552119: BLE_CMD: Command Send Historical Data\n ", sequence: 172),
                       [ConsoleTextLine(text: "146552119: BLE_CMD: Command Send Historical Data", cut: false)])
        XCTAssertEqual(a.add("19, 146552119: BLE: hist transfer start response a", sequence: 173), [])
        XCTAssertEqual(a.pendingText, "19, 146552119: BLE: hist transfer start response a")
        XCTAssertEqual(a.add("ck, start burst\n 19, 146554630: BLE: History burst", sequence: 174),
                       [ConsoleTextLine(text: "19, 146552119: BLE: hist transfer start response ack, start burst",
                                        cut: false)])
        XCTAssertEqual(a.pendingText, "19, 146554630: BLE: History burst")
    }

    func testGapLetsThePieceGoAsCutAndMarksTheNextStart() {
        var a = ConsoleTextAssembler()
        _ = a.add("19, 1: BLE: hist transfer start response a", sequence: 10)
        let out = a.add("tail of another\n 19, 2: next line\n", sequence: 12)
        XCTAssertEqual(out, [
            ConsoleTextLine(text: "19, 1: BLE: hist transfer start response a", cut: true),
            ConsoleTextLine(text: "tail of another", cut: true),
            ConsoleTextLine(text: "19, 2: next line", cut: false),
        ])
        XCTAssertEqual(a.pendingText, "")
    }

    func testSequenceWrapIsContinuous() {
        var a = ConsoleTextAssembler()
        _ = a.add("hello wo", sequence: 255)
        XCTAssertEqual(a.add("rld\n", sequence: 0), [ConsoleTextLine(text: "hello world", cut: false)])
    }

    func testNoSequenceJoinsInOrder() {
        var a = ConsoleTextAssembler()
        _ = a.add("a b", sequence: nil)
        XCTAssertEqual(a.add(" c\nd", sequence: nil), [ConsoleTextLine(text: "a b c", cut: false)])
        XCTAssertEqual(a.pendingText, "d")
    }

    func testResetForgetsSequenceAndPiece() {
        var a = ConsoleTextAssembler()
        _ = a.add("half", sequence: 5)
        a.reset()
        XCTAssertEqual(a.add("fresh\n", sequence: 90), [ConsoleTextLine(text: "fresh", cut: false)])
    }

    func testRunawayPieceIsBounded() {
        var a = ConsoleTextAssembler()
        let out = a.add(String(repeating: "x", count: ConsoleTextAssembler.maxPendingCharacters + 1), sequence: nil)
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].cut)
        XCTAssertEqual(a.pendingText, "")
    }
}
