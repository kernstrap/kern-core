import Foundation

// LOCAL PATCH 196 (Kern): Live Steps and the lock state of WHOOP 5.0/MG firmware 50.43 and later.
//
// Everything in this file is a protocol FACT taken from reverse engineering of the 50.41.1.0 and 50.44.1.0
// firmware images and from real frames (2026-12). Framing is unchanged across those versions (AA01 frames,
// CRC16-MODBUS header, CRC32 payload), so the parsers below run every frame through `verifyFrame(_:family:)`
// before reading a byte. Nothing here sends anything; the app decides when to.

/// A WHOOP 5.0/MG firmware version, `a.b.c.d`, as the GET_HELLO reply (`fw_version`) and the Device
/// Information Service both spell it ("50.44.1.0"). Compared segment by segment, so 50.9 < 50.10.
///
/// Strict on purpose: anything that is not two to four dot-separated integers parses as nil, and every gate
/// that reads a version treats nil as "too old", so an unrecognised string never sends a new command.
public struct StrapFirmwareVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    public init(_ a: Int, _ b: Int, _ c: Int = 0, _ d: Int = 0) { parts = [a, b, c, d] }

    public init?(_ text: String?) {
        guard let text else { return nil }
        let pieces = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(pieces.count) else { return nil }
        var out: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isASCII), let n = Int(piece), n >= 0 else { return nil }
            out.append(n)
        }
        while out.count < 4 { out.append(0) }
        parts = out
    }

    public static func < (l: StrapFirmwareVersion, r: StrapFirmwareVersion) -> Bool {
        for (a, b) in zip(l.parts, r.parts) where a != b { return a < b }
        return false
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// The first firmware that knows GET_HELLO revision 3 and its lock fields. Older firmware answers a
    /// revision-3 hello with "Invalid revision".
    public static let helloRevision3Minimum = StrapFirmwareVersion(50, 43)
    /// The first firmware that knows TOGGLE_REALTIME_STEPS (0xA0) and sends packet 0x29.
    public static let liveStepsMinimum = StrapFirmwareVersion(50, 44)

    /// True when `version` parses and is at least `minimum`. An unknown or unparseable version is false.
    public static func atLeast(_ version: String?, _ minimum: StrapFirmwareVersion) -> Bool {
        guard let v = StrapFirmwareVersion(version) else { return false }
        return v >= minimum
    }
}

/// TOGGLE_REALTIME_STEPS (0xA0) and the packet it starts, REALTIME_STEPS (type 0x29).
///
/// - Request: a 1-byte payload, `01` on, `00` off. The strap turns it off by itself after 12 hours.
/// - Packet: 36 bytes on the wire. The step count is a u16 LE at frame offset 20; the CRC32 covers bytes
///   8 to 31 (the inner record), like every other puffin frame.
/// - The count is the IMU's hardware step counter, a running total that wraps at 65536, not a per-interval
///   delta. It is very likely the same counter history writes to `step_motion_counter@57`; that is NOT proven
///   (see `LiveStepsTracker.Policy.counterIsStepMotionCounter` and the lockstep diagnostic in the app).
public enum Whoop5LiveSteps {
    public static let commandOpcode: UInt8 = 0xA0
    public static let packetType: UInt8 = 0x29
    public static let onPayload: [UInt8] = [0x01]
    public static let offPayload: [UInt8] = [0x00]
    /// The strap's own auto-off.
    public static let strapAutoOffSeconds = 12 * 3_600
    /// Frame offset of the u16 LE step counter.
    public static let counterOffset = 20
    /// Size of the packet on 50.44.1.0. A longer future packet still decodes as long as the counter is in
    /// the verified payload; a shorter one does not.
    public static let knownFrameLength = 36

    public struct Reading: Equatable, Sendable {
        /// The running u16 counter.
        public let counter: Int
    }

    /// The counter from one complete WHOOP 5.0/MG frame, or nil when the frame is not a CRC-valid 0x29
    /// packet long enough to carry it.
    public static func decode(_ frame: [UInt8]) -> Reading? {
        guard frame.count > 8, frame[8] == packetType else { return nil }
        guard verifyFrame(frame, family: .whoop5).ok else { return nil }
        // The counter must sit inside the CRC-covered inner record, i.e. before the 4-byte CRC32 trailer.
        guard frame.count - 4 >= counterOffset + 2 else { return nil }
        return Reading(counter: Int(frame[counterOffset]) | (Int(frame[counterOffset + 1]) << 8))
    }
}

/// The lock state a GET_HELLO revision-3 reply carries (firmware 50.43 and later).
public enum StrapLockState: String, Equatable, Sendable {
    /// Stock 50.43+ without a WHOOP-signed membership token: history (0x16), WHOOP realtime HR (0x03) and the
    /// raw streams are refused. The standard heart-rate service (0x180D) still works.
    case locked
    case unlocked
    /// The strap reports that its lock state has not been set up yet (flag 0x80).
    case notInitialised
    /// A flag byte with neither known bit and not zero.
    case unknown
}

/// GET_HELLO (0x91) revisions and the lock fields of the revision-3 reply.
///
/// Offsets are given in the decoder's `pay[]` terms, which is the response params from the echoed seq on:
/// `pay[0]` echoed seq, `pay[1]` result, then the body. The firmware analysis counts from the body, so body
/// byte N is `pay[N + 2]`. Revision 1 replies with a 107-byte body and has no lock field: byte 103 there means
/// something else and must be ignored. Revision 3 replies with 111 bytes: the lock flags at body 103
/// (`pay[105]`) and a u32 LE seconds counter at body 107 (`pay[109...112]`).
///
/// Verified frames: stock 50.44.1.0 gives 0x40, a bypass-patched 50.44.1.0 gives 0x00, 50.41 revision 1 gives
/// 0x00 (a revision-1 body, so not read).
public enum Whoop5HelloLock {
    public static let opcode: UInt8 = 0x91
    /// The extra hello Kern sends. The rev-1 CLIENT_HELLO stays the static frame in `DeviceFamily`.
    public static let revision3Payload: [UInt8] = [0x03]
    public static let revision1BodyLength = 107
    public static let revision3BodyLength = 111
    public static let lockFlagsPayIndex = 105
    public static let secondsPayIndex = 109

    public struct Reading: Equatable, Sendable {
        public let state: StrapLockState
        public let flags: UInt8
        /// The u32 at body 107. Named for the analysis ("seconds left"); not shown as a countdown anywhere
        /// until a strap has shown what it counts.
        public let secondsLeft: UInt32
        /// The echoed seq (`pay[0]`), to tie the reply to the request.
        public let echoedSeq: UInt8
    }

    public enum Outcome: Equatable, Sendable {
        /// A revision-3 body with its lock fields.
        case lock(Reading)
        /// A successful reply too short to carry the lock fields (a revision-1 body). Not an answer to the
        /// revision-3 request.
        case noLockField(bodyLength: Int)
        /// The strap answered with a result other than SUCCESS (1) or PENDING (2), e.g. "Invalid revision" on old
        /// firmware.
        case refused(result: UInt8)
        /// LOCAL PATCH 226: PENDING (2), the strap's "not ready yet". Seen on a real MG right after its update to
        /// 50.44.1.0 (7 Dec 2026): a 111-byte body of zeros, no name, no version, no lock flags. Not a refusal and
        /// not a lock reading; the app keeps waiting for a SUCCESS reply until its own timeout.
        case pending
    }

    public static func state(forFlags flags: UInt8) -> StrapLockState {
        if flags & 0x80 != 0 { return .notInitialised }
        if flags & 0x40 != 0 { return .locked }
        return flags == 0 ? .unlocked : .unknown
    }

    /// Read the lock fields out of a decoder-style `pay[]` (see the type's note).
    public static func parse(pay: [UInt8]) -> Outcome? {
        guard pay.count >= 2 else { return nil }
        let result = pay[1]
        if result == 2 { return .pending }
        guard result == 1 else { return .refused(result: result) }
        let body = pay.count - 2
        guard body >= revision3BodyLength else { return .noLockField(bodyLength: body) }
        let flags = pay[lockFlagsPayIndex]
        let s = secondsPayIndex
        let seconds = UInt32(pay[s]) | (UInt32(pay[s + 1]) << 8) | (UInt32(pay[s + 2]) << 16) | (UInt32(pay[s + 3]) << 24)
        return .lock(Reading(state: state(forFlags: flags), flags: flags, secondsLeft: seconds, echoedSeq: pay[0]))
    }

    /// The same from a complete WHOOP 5.0/MG frame: nil unless it is a CRC-valid COMMAND_RESPONSE (type 0x24)
    /// to GET_HELLO (cmd 0x91 at frame[10]).
    public static func parse(frame: [UInt8]) -> Outcome? {
        guard frame.count > 11, frame[8] == 0x24, frame[10] == opcode else { return nil }
        guard verifyFrame(frame, family: .whoop5).ok else { return nil }
        let payloadEnd = frame.count - 4
        guard payloadEnd > 11 else { return nil }
        return parse(pay: Array(frame[11..<payloadEnd]))
    }
}
