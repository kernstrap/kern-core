// LOCAL PATCH 178 (not upstream): joins the strap's console chunks back into whole lines for the live
// console page.
//
// A WHOOP 5/MG console record (type 50) carries about 50 bytes of one continuous text stream, so a line
// such as "19, 146552119: BLE: hist transfer start response ack, start burst" arrives split mid-word
// across consecutive records. The stream ends each line with "\n" and starts the next with a space.
// Records are numbered by a wrapping u8 at frame byte 9 (`console_sequence`). Following
// docs/WHOOP5_DEEP_DATA.md, text is joined only across consecutive sequence values; across a gap the
// unfinished piece is let go as a cut line rather than glued to an unrelated one.

import Foundation

/// One finished console line. `cut` means the line lost its start or its end to a sequence gap.
public struct ConsoleTextLine: Equatable, Sendable {
    public let text: String
    public let cut: Bool
    public init(text: String, cut: Bool) { self.text = text; self.cut = cut }
}

/// Pure line assembler for the strap's console stream. Feed chunks in received order.
public struct ConsoleTextAssembler: Sendable {
    /// Text after the last newline, waiting for the rest of its line.
    public private(set) var pending = ""
    /// Whether `pending` began after a sequence gap, so its start may be missing.
    private var pendingCut = false
    private var lastSequence: Int?

    /// Past this length an unfinished line is let go as cut, so a stream that never sends a newline
    /// cannot grow without bound.
    public static let maxPendingCharacters = 2_000

    public init() {}

    /// Add one chunk. `sequence` is the record's wrapping u8, nil where the family has none (the 4.0),
    /// in which case chunks are joined in order without a continuity check.
    public mutating func add(_ chunk: String, sequence: Int?) -> [ConsoleTextLine] {
        var out: [ConsoleTextLine] = []
        if let sequence {
            if let last = lastSequence, sequence != (last + 1) & 0xFF {
                if let cut = takePending(cut: true) { out.append(cut) }
                pendingCut = true
            }
            lastSequence = sequence
        }
        pending += chunk
        var parts = pending.components(separatedBy: "\n")
        let rest = parts.removeLast()
        for (i, part) in parts.enumerated() {
            let text = Self.clean(part)
            if !text.isEmpty { out.append(ConsoleTextLine(text: text, cut: i == 0 && pendingCut)) }
        }
        if !parts.isEmpty { pendingCut = false }
        pending = Self.clean(rest).isEmpty ? "" : rest
        if pending.count > Self.maxPendingCharacters, let cut = takePending(cut: true) { out.append(cut) }
        return out
    }

    /// The unfinished line as it reads now, for showing it while it is still arriving.
    public var pendingText: String { Self.clean(pending) }

    /// Forget everything, for a new connection: sequence numbers do not carry across one.
    public mutating func reset() {
        pending = ""; pendingCut = false; lastSequence = nil
    }

    private mutating func takePending(cut: Bool) -> ConsoleTextLine? {
        let text = Self.clean(pending)
        pending = ""; pendingCut = false
        return text.isEmpty ? nil : ConsoleTextLine(text: text, cut: cut)
    }

    private static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\0", with: "")
    }
}
