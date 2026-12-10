import Foundation
import CryptoKit
import NexCore

/// Hash algorithms the Hash tool offers.
public enum HashAlgorithm: String, CaseIterable, Codable, Sendable, Identifiable {
    case md5, sha1, sha256, sha384, sha512, crc32
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .md5: "MD5"
        case .sha1: "SHA-1"
        case .sha256: "SHA-256"
        case .sha384: "SHA-384"
        case .sha512: "SHA-512"
        case .crc32: "CRC32"
        }
    }
}

/// Streaming hasher: feeds data in chunks so a 10 GB file never sits in memory.
struct MultiHasher {
    private var md5: Insecure.MD5?
    private var sha1: Insecure.SHA1?
    private var sha256: SHA256?
    private var sha384: SHA384?
    private var sha512: SHA512?
    private var crc: CRC32?

    init(_ algorithms: Set<HashAlgorithm>) {
        if algorithms.contains(.md5) { md5 = Insecure.MD5() }
        if algorithms.contains(.sha1) { sha1 = Insecure.SHA1() }
        if algorithms.contains(.sha256) { sha256 = SHA256() }
        if algorithms.contains(.sha384) { sha384 = SHA384() }
        if algorithms.contains(.sha512) { sha512 = SHA512() }
        if algorithms.contains(.crc32) { crc = CRC32() }
    }

    mutating func update(_ data: Data) {
        md5?.update(data: data)
        sha1?.update(data: data)
        sha256?.update(data: data)
        sha384?.update(data: data)
        sha512?.update(data: data)
        crc?.update(data)
    }

    func finalize() -> [HashAlgorithm: String] {
        var out: [HashAlgorithm: String] = [:]
        if let h = md5 { out[.md5] = h.finalize().hex }
        if let h = sha1 { out[.sha1] = h.finalize().hex }
        if let h = sha256 { out[.sha256] = h.finalize().hex }
        if let h = sha384 { out[.sha384] = h.finalize().hex }
        if let h = sha512 { out[.sha512] = h.finalize().hex }
        if let c = crc { out[.crc32] = String(format: "%08x", c.value) }
        return out
    }
}

/// CRC-32 (IEEE 802.3, the one zip and PNG use).
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    private var crc: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { crc ^ 0xFFFF_FFFF }

    mutating func update(_ data: Data) {
        var c = crc
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for byte in buf { c = Self.table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        }
        crc = c
    }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

/// One hashed item (a file or the typed text).
public struct HashResult: Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let size: Int64
    public let digests: [HashAlgorithm: String]
}

/// The Hash tool's job: hashes text or files with the chosen algorithms.
public struct HashOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var algorithms: Set<HashAlgorithm> = [.sha256]
        public var uppercase = false
        public init(algorithms: Set<HashAlgorithm> = [.sha256], uppercase: Bool = false) {
            self.algorithms = algorithms; self.uppercase = uppercase
        }
    }

    public enum Input: Sendable {
        case text(String)
        case files([URL])
    }

    public let input: Input
    public var toolID: String { HashTool.id }
    static let chunkSize = 4 * 1024 * 1024

    public init(input: Input) { self.input = input }

    public func run(options: Options, context: JobContext) async throws -> [HashResult] {
        guard !options.algorithms.isEmpty else { throw JobFailure("Choose at least one algorithm.") }
        switch input {
        case .text(let text):
            var h = MultiHasher(options.algorithms)
            let data = Data(text.utf8)
            h.update(data)
            return [HashResult(name: "Text", size: Int64(data.count), digests: Self.cased(h.finalize(), options.uppercase))]
        case .files(let urls):
            var results: [HashResult] = []
            for (index, url) in urls.enumerated() {
                try context.checkCancellation()
                let result = try SecurityScoped.access(url) {
                    try hashFile(url, options: options, context: context, index: index, count: urls.count)
                }
                results.append(result)
            }
            return results
        }
    }

    private func hashFile(_ url: URL, options: Options, context: JobContext, index: Int, count: Int) throws -> HashResult {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var h = MultiHasher(options.algorithms)
        var done: Int64 = 0
        while true {
            try context.checkCancellation()
            let chunk = try autoreleasepool { try handle.read(upToCount: Self.chunkSize) } ?? Data()
            if chunk.isEmpty { break }
            h.update(chunk)
            done += Int64(chunk.count)
            let fileFraction = size > 0 ? Double(done) / Double(size) : 1
            context.report((Double(index) + fileFraction) / Double(count), url.lastPathComponent)
        }
        return HashResult(name: url.lastPathComponent, size: done, digests: Self.cased(h.finalize(), options.uppercase))
    }

    static func cased(_ d: [HashAlgorithm: String], _ upper: Bool) -> [HashAlgorithm: String] {
        upper ? d.mapValues { $0.uppercased() } : d
    }

    /// Compares a pasted checksum with the results (ignores case, spaces and a leading "0x").
    public static func match(_ expected: String, in results: [HashResult]) -> (String, HashAlgorithm)? {
        var e = expected.lowercased().filter { !$0.isWhitespace }
        if e.hasPrefix("0x") { e.removeFirst(2) }
        guard !e.isEmpty else { return nil }
        for r in results {
            for (alg, value) in r.digests where value.lowercased() == e { return (r.name, alg) }
        }
        return nil
    }
}

