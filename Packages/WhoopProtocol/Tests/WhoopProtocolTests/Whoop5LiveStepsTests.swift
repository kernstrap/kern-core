import XCTest
@testable import WhoopProtocol

/// LOCAL PATCH 196: the Live Steps packet (0x29), the revision-3 hello lock fields and the firmware compare.
/// All frames here are SYNTHETIC, built with the same puffin framing a strap uses; no capture of a real strap
/// (and so no serial or address) is in this file.
final class Whoop5LiveStepsTests: XCTestCase {

    // MARK: firmware version

    func testFirmwareVersionParsesAndCompares() {
        XCTAssertEqual(StrapFirmwareVersion("50.44.1.0")?.parts, [50, 44, 1, 0])
        XCTAssertEqual(StrapFirmwareVersion(" 50.43 ")?.parts, [50, 43, 0, 0])
        XCTAssertTrue(StrapFirmwareVersion("50.44.1.0")! > StrapFirmwareVersion("50.43.9.9")!)
        XCTAssertTrue(StrapFirmwareVersion("50.9.0.0")! < StrapFirmwareVersion("50.10.0.0")!)
        XCTAssertTrue(StrapFirmwareVersion("51.0.0.0")! > StrapFirmwareVersion("50.99.0.0")!)
        XCTAssertEqual(StrapFirmwareVersion("50.44.0.0"), StrapFirmwareVersion(50, 44))
    }

    func testFirmwareVersionRejectsAnythingNotNumeric() {
        for bad in [nil, "", "50", "50.", "50..1", "v50.44", "50.44.1.0.7", "50.44-beta", "50.-1", "５0.44"] as [String?] {
            XCTAssertNil(StrapFirmwareVersion(bad), "\(String(describing: bad))")
        }
    }

    func testGatesAtTheirMinimums() {
        let hello = StrapFirmwareVersion.helloRevision3Minimum
        let steps = StrapFirmwareVersion.liveStepsMinimum
        XCTAssertFalse(StrapFirmwareVersion.atLeast("50.41.1.0", hello))
        XCTAssertFalse(StrapFirmwareVersion.atLeast("50.42.9.9", hello))
        XCTAssertTrue(StrapFirmwareVersion.atLeast("50.43.0.0", hello))
        XCTAssertFalse(StrapFirmwareVersion.atLeast("50.43.5.0", steps))
        XCTAssertTrue(StrapFirmwareVersion.atLeast("50.44.1.0", steps))
        XCTAssertTrue(StrapFirmwareVersion.atLeast("50.45.0.0", steps))
        // Unknown firmware never opens a gate.
        XCTAssertFalse(StrapFirmwareVersion.atLeast(nil, steps))
        XCTAssertFalse(StrapFirmwareVersion.atLeast("unknown", hello))
    }

    // MARK: 0x29 packet

    /// A 36-byte 0x29 frame: inner = [0x29, seq, 0x00] + 21 bytes, the counter at frame 20 = payload index 9.
    private func stepsFrame(counter: Int, seq: UInt8 = 7, fill: UInt8 = 0x5A) -> [UInt8] {
        var payload = [UInt8](repeating: fill, count: 21)
        payload[9] = UInt8(counter & 0xFF)
        payload[10] = UInt8((counter >> 8) & 0xFF)
        return puffinCommandFrame(cmd: 0x00, seq: seq, payload: payload, type: Whoop5LiveSteps.packetType)
    }

    func testStepsPacketShapeMatchesTheFirmware() {
        let f = stepsFrame(counter: 0x1234)
        XCTAssertEqual(f.count, Whoop5LiveSteps.knownFrameLength)
        XCTAssertEqual(f[8], 0x29)
        XCTAssertEqual(f[20], 0x34)
        XCTAssertEqual(f[21], 0x12)
        XCTAssertTrue(verifyFrame(f, family: .whoop5).ok)
    }

    func testStepsPacketDecodesTheCounter() {
        XCTAssertEqual(Whoop5LiveSteps.decode(stepsFrame(counter: 0))?.counter, 0)
        XCTAssertEqual(Whoop5LiveSteps.decode(stepsFrame(counter: 4_321))?.counter, 4_321)
        XCTAssertEqual(Whoop5LiveSteps.decode(stepsFrame(counter: 65_535))?.counter, 65_535)
    }

    func testStepsPacketRejectsBadCrcWrongTypeAndShortFrames() {
        var bad = stepsFrame(counter: 100)
        bad[20] ^= 0x01   // inside the CRC32-covered bytes 8...31
        XCTAssertNil(Whoop5LiveSteps.decode(bad))
        var header = stepsFrame(counter: 100)
        header[4] ^= 0x01  // header CRC16
        XCTAssertNil(Whoop5LiveSteps.decode(header))
        // Same bytes but another packet type (REALTIME_DATA 0x28).
        var payload = [UInt8](repeating: 0, count: 21); payload[9] = 100
        XCTAssertNil(Whoop5LiveSteps.decode(puffinCommandFrame(cmd: 0, seq: 1, payload: payload, type: 0x28)))
        // A valid 0x29 frame too short to carry offset 20 inside its inner record.
        XCTAssertNil(Whoop5LiveSteps.decode(puffinCommandFrame(cmd: 0, seq: 1, payload: [1, 2, 3, 4, 5], type: 0x29)))
        XCTAssertNil(Whoop5LiveSteps.decode([]))
    }

    func testToggleCommandFrames() {
        // TOGGLE_REALTIME_STEPS on/off in puffin framing: inner [0x23, seq, 0xA0, 01|00], 4-aligned.
        let on = puffinCommandFrame(cmd: Whoop5LiveSteps.commandOpcode, seq: 9, payload: Whoop5LiveSteps.onPayload)
        let off = puffinCommandFrame(cmd: Whoop5LiveSteps.commandOpcode, seq: 9, payload: Whoop5LiveSteps.offPayload)
        XCTAssertEqual(Array(on[8...11]), [0x23, 0x09, 0xA0, 0x01])
        XCTAssertEqual(Array(off[8...11]), [0x23, 0x09, 0xA0, 0x00])
        XCTAssertEqual(on.count, 16)
        XCTAssertTrue(verifyFrame(on, family: .whoop5).ok)
    }

    // MARK: hello revisions

    /// The rev-1 CLIENT_HELLO stays exactly the frame it has always been.
    func testRevision1HelloIsUnchanged() {
        XCTAssertEqual(DeviceFamily.whoop5ClientHello,
                       [0xAA, 0x01, 0x08, 0x00, 0x00, 0x01, 0xE6, 0x71, 0x23, 0x01, 0x91, 0x01, 0x36, 0x3E, 0x5C, 0x8D])
        // And the generic builder reproduces it, so the rev-3 frame below is built the same way.
        XCTAssertEqual(puffinCommandFrame(cmd: 0x91, seq: 1, payload: [0x01]), DeviceFamily.whoop5ClientHello)
    }

    func testRevision3HelloFrame() {
        let f = puffinCommandFrame(cmd: Whoop5HelloLock.opcode, seq: 0x22, payload: Whoop5HelloLock.revision3Payload)
        XCTAssertEqual(Array(f[8...11]), [0x23, 0x22, 0x91, 0x03])
        XCTAssertTrue(verifyFrame(f, family: .whoop5).ok)
    }

    /// A decoder-style `pay[]`: echoed seq, result, then a body of `bodyLength` bytes.
    private func helloPay(bodyLength: Int, result: UInt8 = 1, seq: UInt8 = 0x22,
                          flags: UInt8? = nil, seconds: UInt32 = 0) -> [UInt8] {
        var pay = [seq, result] + [UInt8](repeating: 0x11, count: bodyLength)
        pay[93] = 50; pay[94] = 44; pay[95] = 1; pay[96] = 0   // fw at pay[93], as the decoder reads it
        if let flags { pay[105] = flags }
        if bodyLength >= 111 {
            pay[109] = UInt8(seconds & 0xFF); pay[110] = UInt8((seconds >> 8) & 0xFF)
            pay[111] = UInt8((seconds >> 16) & 0xFF); pay[112] = UInt8((seconds >> 24) & 0xFF)
        }
        return pay
    }

    func testRevision3LockFlags() {
        func state(_ flags: UInt8) -> StrapLockState? {
            if case .lock(let r)? = Whoop5HelloLock.parse(pay: helloPay(bodyLength: 111, flags: flags)) { return r.state }
            return nil
        }
        XCTAssertEqual(state(0x40), .locked)      // stock 50.44.1.0
        XCTAssertEqual(state(0x00), .unlocked)    // bypass-patched 50.44.1.0
        XCTAssertEqual(state(0x80), .notInitialised)
        XCTAssertEqual(state(0xC0), .notInitialised)
        XCTAssertEqual(state(0x01), .unknown)
    }

    func testRevision3SecondsAndSeq() {
        guard case .lock(let r)? = Whoop5HelloLock.parse(pay: helloPay(bodyLength: 111, seq: 0x31, flags: 0x40,
                                                                      seconds: 0x0102_0304)) else {
            return XCTFail("expected a lock reading")
        }
        XCTAssertEqual(r.secondsLeft, 0x0102_0304)
        XCTAssertEqual(r.echoedSeq, 0x31)
        XCTAssertEqual(r.flags, 0x40)
    }

    /// Rev 1 has no lock field: a 107-byte body whose byte 103 happens to be 0x40 must NOT read as locked.
    func testRevision1BodyIsNeverReadForLock() {
        XCTAssertEqual(Whoop5HelloLock.parse(pay: helloPay(bodyLength: 107, flags: 0x40)), .noLockField(bodyLength: 107))
    }

    /// LOCAL PATCH 226: the real 50.44.1.0 reply right after the update, PENDING with a zero body.
    func testPendingRevision3IsNotARefusal() {
        XCTAssertEqual(Whoop5HelloLock.parse(pay: [0x2E, 0x02, 0x03] + [UInt8](repeating: 0, count: 110)), .pending)
        XCTAssertEqual(Whoop5HelloLock.parse(pay: [0x2E, 0x02]), .pending)
    }

    func testRefusedRevision3() {
        // Pre-lock firmware answers rev 3 with "Invalid revision": anything but SUCCESS (1).
        XCTAssertEqual(Whoop5HelloLock.parse(pay: [0x22, 0x00]), .refused(result: 0))
        XCTAssertEqual(Whoop5HelloLock.parse(pay: [0x22, 0x03, 0x00]), .refused(result: 3))
        XCTAssertNil(Whoop5HelloLock.parse(pay: [0x22]))
    }

    func testRevision3FromAWholeFrame() {
        let pay = helloPay(bodyLength: 111, flags: 0x40)
        // The reply frame: COMMAND_RESPONSE (0x24), cmd 0x91, then pay. Inner 3 + 113 = 116, no padding.
        let frame = puffinCommandFrame(cmd: 0x91, seq: 0x05, payload: pay, type: 0x24)
        XCTAssertEqual(frame.count, 8 + 116 + 4)
        guard case .lock(let r)? = Whoop5HelloLock.parse(frame: frame) else { return XCTFail("expected a lock reading") }
        XCTAssertEqual(r.state, .locked)
        // The shared decoder still reads the firmware and the serial region the same way from that frame.
        let parsed = parseFrame(frame, family: .whoop5)
        XCTAssertEqual(parsed.parsed["fw_version"]?.stringValue, "50.44.1.0")
        // A rev-1-sized reply frame is no answer to rev 3.
        let rev1 = puffinCommandFrame(cmd: 0x91, seq: 0x05, payload: helloPay(bodyLength: 107), type: 0x24)
        XCTAssertEqual(Whoop5HelloLock.parse(frame: rev1), .noLockField(bodyLength: 107))
        // Corrupted, or another command: nothing.
        var bad = frame; bad[120] ^= 0xFF
        XCTAssertNil(Whoop5HelloLock.parse(frame: bad))
        let other = puffinCommandFrame(cmd: 26, seq: 0x05, payload: pay, type: 0x24)
        XCTAssertNil(Whoop5HelloLock.parse(frame: other))
    }
}
