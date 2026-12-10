import XCTest
import Crypto
@testable import StrandCore

/// LOCAL PATCH 230: a locked backup opens with its code or password and with nothing else.
final class KernBackupLockTests: XCTestCase {
    private func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kbl-\(UUID().uuidString)-\(name)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func plainFile(_ size: Int) throws -> URL {
        let url = temp("plain")
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url)
        return url
    }

    func testRecoveryCodeRoundTripAndForgivingInput() throws {
        let code = KernBackupLock.newRecoveryCode()
        XCTAssertEqual(code.count, 29, "six groups of four with dashes")
        let canonical = try XCTUnwrap(KernBackupLock.normalise(code))
        XCTAssertEqual(KernBackupLock.normalise(canonical.lowercased()), canonical)
        let typed = canonical.replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")
        XCTAssertEqual(KernBackupLock.normalise(typed), canonical, "O and L read as 0 and 1")
        XCTAssertNil(KernBackupLock.normalise(String(canonical.dropLast())), "too short")
        XCTAssertNil(KernBackupLock.normalise(canonical + "!"))
        let salt = KernBackupLock.newSalt()
        XCTAssertEqual(KernBackupLock.key(recoveryCode: code, salt: salt), KernBackupLock.key(recoveryCode: typed, salt: salt))
    }

    func testLockedWithACodeOpensWithItAndNotWithAnother() throws {
        let source = try plainFile(9 << 20)   // three chunks
        let code = KernBackupLock.newRecoveryCode()
        let header = KernBackupLock.Header(mode: .recoveryCode, salt: KernBackupLock.newSalt())
        let locked = temp("locked")
        try KernBackupLock.lock(source, to: locked, header: header,
                                key: try XCTUnwrap(KernBackupLock.key(recoveryCode: code, salt: header.salt)))
        XCTAssertEqual(KernBackupLock.header(of: locked), header)
        XCTAssertNil(KernBackupLock.header(of: source), "a plain backup is not taken for a locked one")

        let opened = temp("opened")
        try KernBackupLock.unlock(locked, to: opened,
                                  key: try XCTUnwrap(KernBackupLock.key(recoveryCode: code, salt: header.salt)))
        XCTAssertEqual(try Data(contentsOf: opened), try Data(contentsOf: source))

        let other = try XCTUnwrap(KernBackupLock.key(recoveryCode: KernBackupLock.newRecoveryCode(), salt: header.salt))
        XCTAssertThrowsError(try KernBackupLock.unlock(locked, to: temp("x"), key: other)) {
            XCTAssertEqual($0 as? KernBackupLock.Failure, .wrongKey)
        }
    }

    func testPasswordLockAndTheFallbackPBKDF2Agree() throws {
        let salt = Data(repeating: 7, count: 16)
        // RFC 7914 §11 vector for PBKDF2-HMAC-SHA256 ("passwd", "salt", 1 round), first 32 bytes.
        let vector = KernBackupLock.pbkdf2(password: Data("passwd".utf8), salt: Data("salt".utf8), rounds: 1)
        XCTAssertEqual(vector.map { String(format: "%02x", $0) }.joined(),
                       "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
        let source = try plainFile(1000)
        let header = KernBackupLock.Header(mode: .password, salt: salt)
        let locked = temp("locked")
        try KernBackupLock.lock(source, to: locked, header: header, key: KernBackupLock.key(password: "correct horse", salt: salt, rounds: 1000))
        let opened = temp("opened")
        try KernBackupLock.unlock(locked, to: opened, key: KernBackupLock.key(password: "correct horse", salt: salt, rounds: 1000))
        XCTAssertEqual(try Data(contentsOf: opened), try Data(contentsOf: source))
        XCTAssertThrowsError(try KernBackupLock.unlock(locked, to: temp("x"),
                                                       key: KernBackupLock.key(password: "correct hors", salt: salt, rounds: 1000)))
    }

    func testACutOrAlteredFileDoesNotOpen() throws {
        let source = try plainFile(5 << 20)   // two chunks
        let code = KernBackupLock.newRecoveryCode()
        let header = KernBackupLock.Header(mode: .recoveryCode, salt: KernBackupLock.newSalt())
        let key = try XCTUnwrap(KernBackupLock.key(recoveryCode: code, salt: header.salt))
        let locked = temp("locked")
        try KernBackupLock.lock(source, to: locked, header: header, key: key)
        var bytes = try Data(contentsOf: locked)

        let cut = temp("cut")
        try bytes.prefix(bytes.count - 2_000_000).write(to: cut)
        XCTAssertThrowsError(try KernBackupLock.unlock(cut, to: temp("x"), key: key))

        let lastChunkOnly = temp("dropped")
        let firstLength = Int(bytes[KernBackupLock.headerSize..<KernBackupLock.headerSize + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        try (bytes.prefix(KernBackupLock.headerSize) + bytes.dropFirst(KernBackupLock.headerSize + 4 + firstLength)).write(to: lastChunkOnly)
        XCTAssertThrowsError(try KernBackupLock.unlock(lastChunkOnly, to: temp("x"), key: key), "a dropped first chunk")

        bytes[KernBackupLock.headerSize + 100] ^= 1
        let flipped = temp("flipped")
        try bytes.write(to: flipped)
        XCTAssertThrowsError(try KernBackupLock.unlock(flipped, to: temp("x"), key: key))

        var swapped = try Data(contentsOf: locked)
        swapped[8] = KernBackupLock.Mode.password.rawValue
        let modeSwap = temp("mode")
        try swapped.write(to: modeSwap)
        XCTAssertThrowsError(try KernBackupLock.unlock(modeSwap, to: temp("x"), key: key), "the header is authenticated")
    }

    func testAnEmptyFileRoundTrips() throws {
        let source = try plainFile(0)
        let header = KernBackupLock.Header(mode: .recoveryCode, salt: KernBackupLock.newSalt())
        let key = try XCTUnwrap(KernBackupLock.key(recoveryCode: KernBackupLock.newRecoveryCode(), salt: header.salt))
        let locked = temp("l"), opened = temp("o")
        try KernBackupLock.lock(source, to: locked, header: header, key: key)
        try KernBackupLock.unlock(locked, to: opened, key: key)
        XCTAssertEqual(try Data(contentsOf: opened), Data())
    }
}
