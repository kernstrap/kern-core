import Foundation
import Crypto
#if canImport(CommonCrypto)
import CommonCrypto
#endif

// LOCAL PATCH 230: Kern's locked backups.
//
// A locked backup is the ordinary `.noopbak` zip, sealed:
//
//   "KERNBAK1" | mode (1 byte: 1 recovery code, 2 password) | salt (16 bytes) | the sealed body
//   body = per chunk of at most 4 MiB: UInt32 BE length, then the AES-256-GCM combined box (nonce, ciphertext, tag)
//
// Each chunk is sealed with the header, its index and whether it is the last as additional data, so the mode and
// salt cannot be swapped and chunks cannot be reordered, dropped or cut off without opening failing.
//
// The key comes from one of two secrets, never stored in the file:
//  - a recovery code, 24 characters of Crockford base32 (120 random bits), kept in the iCloud Keychain so a new
//    iPhone on the same Apple ID opens the backups with nothing typed, and shown once to be written down;
//    key = HKDF-SHA256(code bytes, salt, "kern-backup-v1");
//  - a password the wearer chose; key = PBKDF2-HMAC-SHA256(password, salt, 600 000 rounds).
public enum KernBackupLock {
    public static let magic = Data("KERNBAK1".utf8)
    public static let headerSize = 8 + 1 + 16
    public static let chunk = 4 << 20
    public static let passwordRounds: UInt32 = 600_000

    public enum Mode: UInt8, Codable, Sendable { case recoveryCode = 1, password = 2 }

    public struct Header: Equatable, Sendable {
        public let mode: Mode
        public let salt: Data
        public init(mode: Mode, salt: Data) { self.mode = mode; self.salt = salt }
        public var bytes: Data { magic + Data([mode.rawValue]) + salt }
    }

    public enum Failure: Error, Equatable { case notLocked, wrongKey, damaged, io(String) }

    public static func newSalt() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    // MARK: Recovery code

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// 120 random bits as 24 characters, shown in six groups of four.
    public static func newRecoveryCode() -> String {
        let bytes = (0..<15).map { _ in UInt8.random(in: 0...255) }
        return format(encode(bytes))
    }

    /// The canonical 24 characters of a typed or pasted code: case, spaces and dashes ignored, O read as 0,
    /// I and L as 1, U as V. Nil when it is not 24 valid characters.
    public static func normalise(_ text: String) -> String? {
        var out = ""
        for ch in text.uppercased() {
            switch ch {
            case " ", "-", "\n", "\t": continue
            case "O": out.append("0")
            case "I", "L": out.append("1")
            case "U": out.append("V")
            default:
                guard alphabet.contains(ch) else { return nil }
                out.append(ch)
            }
        }
        return out.count == 24 ? out : nil
    }

    public static func format(_ canonical: String) -> String {
        stride(from: 0, to: canonical.count, by: 4).map { start -> String in
            let a = canonical.index(canonical.startIndex, offsetBy: start)
            let b = canonical.index(a, offsetBy: min(4, canonical.count - start))
            return String(canonical[a..<b])
        }.joined(separator: "-")
    }

    static func encode(_ bytes: [UInt8]) -> String {
        var bits = 0, value = 0, out = ""
        for byte in bytes {
            value = (value << 8) | Int(byte); bits += 8
            while bits >= 5 { out.append(alphabet[(value >> (bits - 5)) & 31]); bits -= 5 }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }

    static func decode(_ canonical: String) -> [UInt8]? {
        var bits = 0, value = 0, out: [UInt8] = []
        for ch in canonical {
            guard let v = alphabet.firstIndex(of: ch) else { return nil }
            value = (value << 5) | v; bits += 5
            if bits >= 8 { out.append(UInt8((value >> (bits - 8)) & 0xFF)); bits -= 8 }
        }
        return out
    }

    // MARK: Keys

    public static func key(recoveryCode: String, salt: Data) -> SymmetricKey? {
        guard let canonical = normalise(recoveryCode), let bytes = decode(canonical) else { return nil }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes), salt: salt,
                                      info: Data("kern-backup-v1".utf8), outputByteCount: 32)
    }

    public static func key(password: String, salt: Data, rounds: UInt32 = passwordRounds) -> SymmetricKey {
        SymmetricKey(data: pbkdf2(password: Data(password.utf8), salt: salt, rounds: rounds))
    }

    static func pbkdf2(password: Data, salt: Data, rounds: UInt32) -> Data {
        #if canImport(CommonCrypto)
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { outBytes in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pw.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                         s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                                         outBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        if status == kCCSuccess { return out }
        #endif
        // RFC 8018, one 32-byte block: the same answer as CommonCrypto, slower.
        let key = SymmetricKey(data: password)
        var u = Data(HMAC<SHA256>.authenticationCode(for: salt + Data([0, 0, 0, 1]), using: key))
        var t = [UInt8](u)
        if rounds > 1 {
            for _ in 1..<rounds {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                for (i, b) in u.enumerated() { t[i] ^= b }
            }
        }
        return Data(t)
    }

    // MARK: Files

    /// The header of `url`, or nil when the file is not a locked backup (a plain `.noopbak`).
    public static func header(of url: URL) -> Header? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: headerSize) else { return nil }
        return header(head)
    }

    public static func header(_ head: Data) -> Header? {
        guard head.count >= headerSize, head.prefix(8) == magic,
              let mode = Mode(rawValue: head[head.startIndex + 8]) else { return nil }
        return Header(mode: mode, salt: Data(head[(head.startIndex + 9)..<(head.startIndex + headerSize)]))
    }

    static func additionalData(header: Header, index: UInt64, last: Bool) -> Data {
        var data = header.bytes
        withUnsafeBytes(of: index.bigEndian) { data.append(contentsOf: $0) }
        data.append(last ? 1 : 0)
        return data
    }

    /// Seals `source` into `destination`.
    public static func lock(_ source: URL, to destination: URL, header: Header, key: SymmetricKey) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue ?? 0
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.write(contentsOf: header.bytes)
        var index: UInt64 = 0, done = 0
        repeat {
            let plain = try input.read(upToCount: chunk) ?? Data()
            done += plain.count
            let last = done >= size
            guard let sealed = try AES.GCM.seal(plain, using: key,
                                                authenticating: additionalData(header: header, index: index, last: last)).combined
            else { throw Failure.io("seal") }
            var length = UInt32(sealed.count).bigEndian
            try output.write(contentsOf: Data(bytes: &length, count: 4))
            try output.write(contentsOf: sealed)
            index += 1
            if last { break }
        } while true
        try output.synchronize()
    }

    /// Opens `source` into `destination`. `.wrongKey` when the first chunk does not open (the usual sign of a
    /// wrong code or password), `.damaged` when a later one does not or the file ends early.
    public static func unlock(_ source: URL, to destination: URL, key: SymmetricKey) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard let head = try input.read(upToCount: headerSize), let header = header(head) else { throw Failure.notLocked }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var index: UInt64 = 0
        while true {
            guard let lengthBytes = try input.read(upToCount: 4), lengthBytes.count == 4 else {
                throw Failure.damaged
            }
            let length = Int(lengthBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length >= 28, length <= chunk + 64, let sealed = try input.read(upToCount: length), sealed.count == length,
                  let box = try? AES.GCM.SealedBox(combined: sealed) else { throw Failure.damaged }
            if let plain = try? AES.GCM.open(box, using: key,
                                             authenticating: additionalData(header: header, index: index, last: true)) {
                try output.write(contentsOf: plain)
                let rest = try input.read(upToCount: 1) ?? Data()
                guard rest.isEmpty else { throw Failure.damaged }
                return
            }
            guard let plain = try? AES.GCM.open(box, using: key,
                                                authenticating: additionalData(header: header, index: index, last: false))
            else { throw index == 0 ? Failure.wrongKey : Failure.damaged }
            try output.write(contentsOf: plain)
            index += 1
        }
    }
}
