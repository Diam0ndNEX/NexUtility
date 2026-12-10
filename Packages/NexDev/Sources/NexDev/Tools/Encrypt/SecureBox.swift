import Foundation
import CryptoKit
import CommonCrypto
import NexCore

public enum SecureBoxError: LocalizedError, Equatable {
    case emptyPassword
    case notEncrypted
    case wrongPasswordOrDamaged
    case keyDerivation
    public var errorDescription: String? {
        switch self {
        case .emptyPassword: "Enter a password."
        case .notEncrypted: "This isn't text or a file encrypted by NexUtility."
        case .wrongPasswordOrDamaged: "Wrong password, or the data was changed or cut off."
        case .keyDerivation: "Couldn't derive a key from the password."
        }
    }
}

/// Password-based AES-256-GCM. Keys come from PBKDF2-HMAC-SHA256 with a random salt.
///
/// Text format (Base64 of): "NXE1" | iterations (UInt32 BE) | salt (16) | nonce (12) | ciphertext | tag (16)
/// File format: "NXF1" | iterations (UInt32 BE) | salt (16) | chunk size (UInt32 BE) | chunks…
/// Each chunk: nonce (12) | ciphertext | tag (16), sealed with the header + chunk index + last-chunk flag as
/// authenticated data, so chunks can't be reordered, dropped or cut off without the password check failing.
public enum SecureBox {
    public static let defaultIterations: UInt32 = 600_000
    static let textMagic = Data("NXE1".utf8)
    static let fileMagic = Data("NXF1".utf8)
    public static let fileExtension = "nxenc"

    public static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        guard !password.isEmpty else { throw SecureBoxError.emptyPassword }
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var key = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { s in
            pw.withUnsafeBufferPointer { p in
                p.baseAddress!.withMemoryRebound(to: Int8.self, capacity: pw.count) { pp in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pp, pw.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &key, key.count)
                }
            }
        }
        guard status == Int32(kCCSuccess) else { throw SecureBoxError.keyDerivation }
        return SymmetricKey(data: key)
    }

    static func random(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    static func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    static func readBE32(_ d: Data, at i: Int) -> UInt32 {
        d[d.startIndex + i..<d.startIndex + i + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    // MARK: Text

    public static func encrypt(_ text: String, password: String, iterations: UInt32 = defaultIterations) throws -> String {
        let salt = random(16)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let header = textMagic + be32(iterations) + salt
        let box = try AES.GCM.seal(Data(text.utf8), using: key, authenticating: header)
        guard let combined = box.combined else { throw SecureBoxError.keyDerivation }
        return (header + combined).base64EncodedString()
    }

    public static func looksEncrypted(_ s: String) -> Bool {
        guard let d = Data(base64Encoded: s.filter { !$0.isWhitespace }) else { return false }
        return d.count >= 4 + 4 + 16 + 12 + 16 && d.prefix(4) == textMagic
    }

    public static func decrypt(_ s: String, password: String) throws -> String {
        guard let d = Data(base64Encoded: s.filter { !$0.isWhitespace }), d.count >= 52, d.prefix(4) == textMagic else {
            throw SecureBoxError.notEncrypted
        }
        let iterations = readBE32(d, at: 4)
        guard iterations >= 1000, iterations <= 50_000_000 else { throw SecureBoxError.notEncrypted }
        let header = d.prefix(24)
        let salt = d.subdata(in: d.startIndex + 8..<d.startIndex + 24)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: d.suffix(from: d.startIndex + 24))
            let plain = try AES.GCM.open(box, using: key, authenticating: header)
            return String(decoding: plain, as: UTF8.self)
        } catch { throw SecureBoxError.wrongPasswordOrDamaged }
    }

    // MARK: Files

    public static let chunkSize = 1 << 20

    static func chunkAAD(_ header: Data, index: UInt64, last: Bool) -> Data {
        header + withUnsafeBytes(of: index.bigEndian) { Data($0) } + Data([last ? 1 : 0])
    }

    /// Encrypts `source` into `destination`, streaming 1 MB at a time.
    public static func encryptFile(_ source: URL, to destination: URL, password: String, iterations: UInt32 = defaultIterations,
                                   progress: (Double) -> Void = { _ in }) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let salt = random(16)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let header = fileMagic + be32(iterations) + salt + be32(UInt32(chunkSize))
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        try output.write(contentsOf: header)
        let count = max(1, Int((size + Int64(chunkSize) - 1) / Int64(chunkSize)))
        for i in 0..<count {
            try Task.checkCancellation()
            let chunk = try autoreleasepool { try input.read(upToCount: chunkSize) ?? Data() }
            let box = try AES.GCM.seal(chunk, using: key, authenticating: chunkAAD(header, index: UInt64(i), last: i == count - 1))
            guard let combined = box.combined else { throw SecureBoxError.keyDerivation }
            try output.write(contentsOf: combined)
            progress(Double(i + 1) / Double(count))
        }
    }

    public static func isEncryptedFile(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 4)) == fileMagic
    }

    public static func decryptFile(_ source: URL, to destination: URL, password: String, progress: (Double) -> Void = { _ in }) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard let header = try input.read(upToCount: 28), header.count == 28, header.prefix(4) == fileMagic else {
            throw SecureBoxError.notEncrypted
        }
        let iterations = readBE32(header, at: 4)
        let chunk = Int(readBE32(header, at: 24))
        guard iterations >= 1000, iterations <= 50_000_000, chunk > 0, chunk <= 64 << 20 else { throw SecureBoxError.notEncrypted }
        let key = try deriveKey(password: password, salt: header.subdata(in: header.startIndex + 8..<header.startIndex + 24), iterations: iterations)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        var ok = false
        defer {
            try? output.close()
            if !ok { try? FileManager.default.removeItem(at: destination) }
        }
        let sealedChunk = 12 + chunk + 16
        var offset: Int64 = 28
        var index: UInt64 = 0
        var sawLast = false
        while offset < size {
            try Task.checkCancellation()
            let data = try autoreleasepool { try input.read(upToCount: sealedChunk) ?? Data() }
            guard data.count >= 28 else { throw SecureBoxError.wrongPasswordOrDamaged }
            offset += Int64(data.count)
            let last = offset >= size
            do {
                let box = try AES.GCM.SealedBox(combined: data)
                try output.write(contentsOf: try AES.GCM.open(box, using: key, authenticating: chunkAAD(header, index: index, last: last)))
            } catch { throw SecureBoxError.wrongPasswordOrDamaged }
            sawLast = last
            index += 1
            progress(size > 0 ? Double(offset) / Double(size) : 1)
        }
        guard sawLast else { throw SecureBoxError.wrongPasswordOrDamaged }
        ok = true
    }
}

/// Encrypts or decrypts files as a background job with History.
public struct FileCryptOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var decrypt = false
        public init(decrypt: Bool = false) { self.decrypt = decrypt }
    }
    public let files: [URL]
    let password: String
    let outputFolder: URL
    public var toolID: String { EncryptTool.id }

    public init(files: [URL], password: String, outputFolder: URL = NexPaths.defaultOutputFolder) {
        self.files = files; self.password = password; self.outputFolder = outputFolder
    }

    public func run(options: Options, context: JobContext) async throws -> [URL] {
        guard !password.isEmpty else { throw SecureBoxError.emptyPassword }
        var out: [URL] = []
        for (i, url) in files.enumerated() {
            try context.checkCancellation()
            let name = url.lastPathComponent
            let target: String
            if options.decrypt {
                target = name.hasSuffix(".\(SecureBox.fileExtension)") ? String(name.dropLast(SecureBox.fileExtension.count + 1)) : name + ".decrypted"
            } else {
                target = name + "." + SecureBox.fileExtension
            }
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try SecurityScoped.access(url) {
                let report: (Double) -> Void = { f in
                    context.report((Double(i) + f) / Double(files.count), "\(options.decrypt ? "Decrypting" : "Encrypting") \(name)")
                }
                if options.decrypt {
                    try SecureBox.decryptFile(url, to: temp, password: password, progress: report)
                } else {
                    try SecureBox.encryptFile(url, to: temp, password: password, progress: report)
                }
            }
            out.append(try context.commit(temp, to: outputFolder, name: target))
        }
        return out
    }
}
