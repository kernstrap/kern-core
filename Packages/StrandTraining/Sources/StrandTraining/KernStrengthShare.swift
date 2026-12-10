import Foundation

//
// What a package holds: the wrist's 100 Hz motion (6 axes) and the sets the wearer ticked, with exercise names,
// reps and weights. Every time is in seconds from the first motion second, so nothing in it says when the
// workout happened beyond the day. What it never holds: a device id, the workout's or session's ids, heart rate,
// clock times, a name or a place. `forbiddenKeys` is the list the test checks the header against.
//
// Layout, so the server side can read it with nothing but zlib:
//   "KERNSHR1" | u32 BE header length | header JSON (UTF-8) | records
//   record = i32 BE second offset from the first second | 600 × i16 LE (ax ×100, ay ×100, … gz ×100, axis-major)
// The whole package is then deflated (raw zlib stream, what Apple's `.zlib` writes).
public enum KernStrengthShare {
    public static let magic = Data("KERNSHR1".utf8)
    public static let schema = "kern-strength-share/1"
    public static let sampleRate = 100
    public static let axes = 6
    public static let forbiddenKeys: Set<String> = ["deviceId", "device_id", "workoutId", "sessionId", "setId",
                                                    "atMs", "firstStartMs", "closedAtMs", "name", "email",
                                                    "latitude", "longitude", "hr", "bpm", "heart_rate"]

    /// One second of motion as stored on the phone: the strap's unix second and 600 raw values, axis-major.
    public struct Second: Equatable, Sendable {
        public let ts: Int64
        public let columns: [Int16]
        public init(ts: Int64, columns: [Int16]) { self.ts = ts; self.columns = columns }
    }

    /// One tick of a set as the recorder wrote it.
    public struct Tick: Equatable, Sendable {
        public let atMs: Int64
        public let exerciseIndex: Int
        public let exerciseId: String
        public let setIndex: Int
        public let reps: Int?
        public let weightKg: Double?
        public let completed: Bool
        public init(atMs: Int64, exerciseIndex: Int, exerciseId: String, setIndex: Int, reps: Int?,
                    weightKg: Double?, completed: Bool) {
            self.atMs = atMs; self.exerciseIndex = exerciseIndex; self.exerciseId = exerciseId
            self.setIndex = setIndex; self.reps = reps; self.weightKg = weightKg; self.completed = completed
        }
    }

    /// The header without the motion: what a test and the server read.
    public static func header(shareId: String, seconds: [Second], ticks: [Tick], exerciseTitles: [String: String],
                              day: String, appVersion: String, firmware: String?) -> [String: Any] {
        let start = seconds.map(\.ts).min() ?? 0
        var exercises: [Int: String] = [:]
        for tick in ticks { exercises[tick.exerciseIndex] = exerciseTitles[tick.exerciseId] ?? tick.exerciseId }
        let sets: [[String: Any]] = ticks.sorted { $0.atMs < $1.atMs }.map { tick in
            var row: [String: Any] = [
                "t": Double(tick.atMs - start * 1_000) / 1_000,
                "exercise": tick.exerciseIndex,
                "set": tick.setIndex,
                "done": tick.completed,
            ]
            if let reps = tick.reps { row["reps"] = reps }
            if let kg = tick.weightKg { row["kg"] = kg }
            return row
        }
        var header: [String: Any] = [
            "schema": schema,
            "share": shareId,
            "day": day,
            "sample_rate_hz": sampleRate,
            "axes": axes,
            "axis_order": ["ax", "ay", "az", "gx", "gy", "gz"],
            "seconds": seconds.count,
            "span_s": Int((seconds.map(\.ts).max() ?? start) - start) + (seconds.isEmpty ? 0 : 1),
            "exercises": exercises.keys.sorted().map { ["index": $0, "title": exercises[$0] ?? ""] },
            "sets": sets,
            "app_version": appVersion,
        ]
        if let firmware { header["firmware"] = firmware }
        return header
    }

    /// The package before compression.
    public static func package(shareId: String, seconds: [Second], ticks: [Tick], exerciseTitles: [String: String],
                               day: String, appVersion: String, firmware: String?) -> Data? {
        let ordered = Dictionary(seconds.map { ($0.ts, $0) }, uniquingKeysWith: { a, _ in a }).values
            .filter { $0.columns.count == sampleRate * axes }
            .sorted { $0.ts < $1.ts }
        guard let first = ordered.first else { return nil }
        let head = header(shareId: shareId, seconds: ordered, ticks: ticks, exerciseTitles: exerciseTitles,
                          day: day, appVersion: appVersion, firmware: firmware)
        guard let json = try? JSONSerialization.data(withJSONObject: head, options: [.sortedKeys]) else { return nil }
        var data = magic
        appendBE(UInt32(json.count), to: &data)
        data.append(json)
        data.reserveCapacity(data.count + ordered.count * (4 + sampleRate * axes * 2))
        for second in ordered {
            appendBE(UInt32(bitPattern: Int32(truncatingIfNeeded: second.ts - first.ts)), to: &data)
            for value in second.columns {
                let bits = UInt16(bitPattern: value)
                data.append(UInt8(bits & 0xFF)); data.append(UInt8(bits >> 8))
            }
        }
        return data
    }

    /// Reads a package back (tests; the same steps the server-side reader takes).
    public static func read(_ data: Data) -> (header: [String: Any], offsets: [Int], seconds: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, Data(bytes[0..<8]) == magic else { return nil }
        let length = Int(UInt32(bytes[8]) << 24 | UInt32(bytes[9]) << 16 | UInt32(bytes[10]) << 8 | UInt32(bytes[11]))
        guard 12 + length <= bytes.count,
              let head = (try? JSONSerialization.jsonObject(with: Data(bytes[12..<12 + length]))) as? [String: Any]
        else { return nil }
        var offset = 12 + length, offsets: [Int] = []
        let recordBytes = 4 + sampleRate * axes * 2
        while offset + recordBytes <= bytes.count {
            let raw = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
            offsets.append(Int(Int32(bitPattern: raw)))
            offset += recordBytes
        }
        return (head, offsets, offsets.count)
    }

    /// Every key anywhere in a header, for the privacy test.
    public static func allKeys(_ value: Any) -> Set<String> {
        if let dict = value as? [String: Any] {
            return dict.reduce(into: Set(dict.keys)) { $0.formUnion(allKeys($1.value)) }
        }
        if let list = value as? [Any] { return list.reduce(into: Set<String>()) { $0.formUnion(allKeys($1)) } }
        return []
    }

    private static func appendBE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value >> 24)); data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF)); data.append(UInt8(value & 0xFF))
    }
}
