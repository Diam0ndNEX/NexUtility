import Foundation
import Testing
@testable import NexDev

@Suite struct SecureBoxTests {
    @Test func textRoundTrip() throws {
        let secret = "Grüße aus Wien 🔐\nline 2"
        let enc = try SecureBox.encrypt(secret, password: "correct horse", iterations: 2000)
        #expect(SecureBox.looksEncrypted(enc))
        #expect(!SecureBox.looksEncrypted("hello"))
        #expect(try SecureBox.decrypt(enc, password: "correct horse") == secret)
        #expect(throws: SecureBoxError.wrongPasswordOrDamaged) { try SecureBox.decrypt(enc, password: "wrong") }
        // Same input twice gives different output (random salt and nonce).
        #expect(try SecureBox.encrypt(secret, password: "correct horse", iterations: 2000) != enc)
    }

    @Test func tamperingIsDetected() throws {
        let enc = try SecureBox.encrypt("hello", password: "pw", iterations: 2000)
        var d = Data(base64Encoded: enc)!
        d[d.count - 20] ^= 0x01
        #expect(throws: SecureBoxError.wrongPasswordOrDamaged) { try SecureBox.decrypt(d.base64EncodedString(), password: "pw") }
        #expect(throws: SecureBoxError.notEncrypted) { try SecureBox.decrypt("aGVsbG8=", password: "pw") }
        #expect(throws: SecureBoxError.emptyPassword) { try SecureBox.encrypt("x", password: "") }
    }

    @Test func pbkdf2KnownVector() throws {
        // RFC 7914 §11 PBKDF2-HMAC-SHA256 vector: P="passwd", S="salt", c=1, first 32 bytes.
        let key = try SecureBox.deriveKey(password: "passwd", salt: Data("salt".utf8), iterations: 1)
        let hex = key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        #expect(hex == "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
    }

    @Test func fileRoundTripAcrossChunks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for size in [0, 10, SecureBox.chunkSize, SecureBox.chunkSize * 2 + 123] {
            let src = dir.appendingPathComponent("in-\(size)"), enc = dir.appendingPathComponent("enc-\(size)"), out = dir.appendingPathComponent("out-\(size)")
            let data = Data((0..<size).map { UInt8($0 % 251) })
            try data.write(to: src)
            try SecureBox.encryptFile(src, to: enc, password: "pw", iterations: 2000)
            #expect(SecureBox.isEncryptedFile(enc))
            try SecureBox.decryptFile(enc, to: out, password: "pw")
            #expect(try Data(contentsOf: out) == data, "size \(size)")
        }
        // Cutting off the last chunk must fail, and leave no partial output.
        let big = dir.appendingPathComponent("enc-\(SecureBox.chunkSize * 2 + 123)")
        let full = try Data(contentsOf: big)
        let cut = dir.appendingPathComponent("cut")
        try full.prefix(28 + (12 + SecureBox.chunkSize + 16) * 2).write(to: cut)
        let out = dir.appendingPathComponent("cut-out")
        #expect(throws: SecureBoxError.wrongPasswordOrDamaged) { try SecureBox.decryptFile(cut, to: out, password: "pw") }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(throws: SecureBoxError.wrongPasswordOrDamaged) { try SecureBox.decryptFile(big, to: out, password: "nope") }
    }
}

@Suite struct PasswordTests {
    @Test func commonPasswordsAreVeryWeak() {
        for p in ["password", "123456", "P@ssw0rd", "qwerty123", "Passwort1!"] {
            #expect(PasswordStrength.evaluate(p).score == 0, "\(p)")
        }
    }

    @Test func patternsScoreLow() {
        #expect(PasswordStrength.evaluate("Summer2024!").score <= 2)
        #expect(PasswordStrength.evaluate("asdfghjkl").score <= 1)
        #expect(PasswordStrength.evaluate("aaaaaaaaaaaa").score <= 1)
        #expect(PasswordStrength.evaluate("abcdefgh").score <= 1)
        #expect(!PasswordStrength.evaluate("qwertyuiop12").warnings.isEmpty)
    }

    @Test func randomLongPasswordsAreStrong() {
        #expect(PasswordStrength.evaluate("vT7#qL2!mZ9@xR4$").score == 4)
        #expect(PasswordStrength.evaluate("Orbit-Velvet-Tapir-Mosaic-Quill7").score >= 3)
    }

    @Test func generator() {
        var o = PasswordGenerator.Options()
        o.length = 24
        let p = PasswordGenerator.password(o)
        #expect(p.count == 24)
        #expect(p.contains { $0.isUppercase } && p.contains { $0.isLowercase } && p.contains { $0.isNumber })
        #expect(!p.contains { "Il1O0o".contains($0) })
        o.symbols = false; o.upper = false; o.digits = false
        #expect(PasswordGenerator.password(o).allSatisfy { $0.isLowercase })
        o.words = 6; o.separator = "-"
        #expect(PasswordGenerator.passphrase(o).split(separator: "-").count == 6)
        #expect(PasswordGenerator.passphraseBits(o) > 50)
        #expect(Set(PassphraseWords.list).count == PassphraseWords.list.count)
    }

    @Test func pwnedHashSplitsSHA1() {
        let h = PasswordStrength.pwnedHash("password")
        #expect(h.prefix == "5BAA6")
        #expect(h.suffix == "1E4C9B93F3F0682250B6CF8331B7EE68FD8")
    }

    @Test func crackTimeText() {
        #expect(PasswordStrength.crackTime(0.5) == "instantly")
        #expect(PasswordStrength.crackTime(7200) == "2 hours")
    }
}
