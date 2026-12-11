import Foundation

public enum IdentifierKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case uuid4, uuid7, ulid, nanoid, randomString, randomNumber
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .uuid4: "UUID v4 (random)"
        case .uuid7: "UUID v7 (time-ordered)"
        case .ulid: "ULID"
        case .nanoid: "Nano ID"
        case .randomString: "Random string"
        case .randomNumber: "Random number"
        }
    }
}

public struct GeneratorOptions: Codable, Hashable, Sendable {
    public var kind: IdentifierKind = .uuid4
    public var count = 5
    public var uppercase = false
    public var hyphens = true
    public var length = 21
    public var useUpper = true
    public var useLower = true
    public var useDigits = true
    public var useSymbols = false
    public var customAlphabet = ""
    public var excludeLookAlikes = false
    public var minValue = 1
    public var maxValue = 100
    public var unique = false
    public init() {}

    public var alphabet: [Character] {
        if !customAlphabet.isEmpty { return Array(Set(customAlphabet)).sorted() }
        var s = ""
        if useUpper { s += "ABCDEFGHIJKLMNOPQRSTUVWXYZ" }
        if useLower { s += "abcdefghijklmnopqrstuvwxyz" }
        if useDigits { s += "0123456789" }
        if useSymbols { s += "!#$%&*+-=?@^_~.,:;" }
        if excludeLookAlikes { s.removeAll { "O0Il1|".contains($0) } }
        return Array(s)
    }
}

public enum IdentifierGenerator {
    public static let maxCount = 10_000

    public static func generate(_ o: GeneratorOptions, now: Date = Date()) throws -> [String] {
        let n = min(max(o.count, 1), maxCount)
        switch o.kind {
        case .uuid4: return (0..<n).map { _ in format(UUID().uuidString, o) }
        case .uuid7:
            var gen = SystemRandomNumberGenerator()
            var last: (ms: UInt64, counter: UInt16) = (0, 0)
            return (0..<n).map { _ in
                let ms = UInt64(now.timeIntervalSince1970 * 1000)
                // Monotonic within the same millisecond: a 12-bit counter in rand_a (RFC 9562 method 1).
                if ms == last.ms { last.counter &+= 1 } else { last = (ms, UInt16.random(in: 0..<0x400, using: &gen)) }
                return format(uuid7(ms: ms, counter: last.counter, using: &gen).uuidString, o)
            }
        case .ulid:
            let s = ulids(count: n, now: now)
            return o.uppercase ? s : s.map { $0.lowercased() }
        case .nanoid:
            let alpha = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
            return (0..<n).map { _ in random(alphabet: alpha, length: max(1, o.length)) }
        case .randomString:
            let alpha = o.alphabet
            guard !alpha.isEmpty else { throw CodecError("Pick at least one character set.") }
            return (0..<n).map { _ in random(alphabet: alpha, length: max(1, min(o.length, 4096))) }
        case .randomNumber:
            guard o.minValue <= o.maxValue else { throw CodecError("The minimum must not be larger than the maximum.") }
            let span = UInt64(Int64(o.maxValue) - Int64(o.minValue)) + 1
            if o.unique {
                guard UInt64(n) <= span else { throw CodecError("Only \(span) different numbers fit between \(o.minValue) and \(o.maxValue).") }
                var seen = Set<Int>()
                var out: [Int] = []
                if span <= 200_000 && UInt64(n) * 2 > span {
                    out = Array((o.minValue...o.maxValue).shuffled().prefix(n))
                } else {
                    while out.count < n { let v = Int.random(in: o.minValue...o.maxValue); if seen.insert(v).inserted { out.append(v) } }
                }
                return out.map(String.init)
            }
            return (0..<n).map { _ in String(Int.random(in: o.minValue...o.maxValue)) }
        }
    }

    static func format(_ uuid: String, _ o: GeneratorOptions) -> String {
        var s = o.uppercase ? uuid.uppercased() : uuid.lowercased()
        if !o.hyphens { s.removeAll { $0 == "-" } }
        return s
    }

    /// Unbiased pick from the alphabet (rejection sampling through Int.random).
    public static func random(alphabet: [Character], length: Int) -> String {
        var gen = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &gen)] })
    }

    public static func uuid7<G: RandomNumberGenerator>(ms: UInt64, counter: UInt16, using gen: inout G) -> UUID {
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<6 { b[i] = UInt8((ms >> (8 * (5 - UInt64(i)))) & 0xFF) }
        let randA = counter & 0x0FFF
        b[6] = 0x70 | UInt8(randA >> 8)
        b[7] = UInt8(randA & 0xFF)
        let r = gen.next()
        for i in 8..<16 { b[i] = UInt8((r >> (8 * UInt64(i - 8))) & 0xFF) }
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static let crockford = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// ULIDs; several in the same millisecond increase by one so they stay sorted.
    public static func ulids(count: Int, now: Date) -> [String] {
        let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        var rand = (0..<10).map { _ in UInt8.random(in: 0...255) }
        var out: [String] = []
        for k in 0..<count {
            if k > 0 {
                // Increment the 80-bit random part.
                var i = 9
                while i >= 0 { rand[i] &+= 1; if rand[i] != 0 { break }; i -= 1 }
            }
            out.append(ulid(ms: ms, random: rand))
        }
        return out
    }

    public static func ulid(ms: UInt64, random: [UInt8]) -> String {
        var s = ""
        for i in (0..<10).reversed() { s.append(crockford[Int((ms >> (UInt64(i) * 5)) & 31)]) }
        // 80 bits → 16 chars.
        var bits = 0, buffer: UInt32 = 0
        for byte in random {
            buffer = (buffer << 8) | UInt32(byte); bits += 8
            while bits >= 5 { s.append(crockford[Int((buffer >> UInt32(bits - 5)) & 31)]); bits -= 5 }
            buffer &= (1 << UInt32(bits)) - 1
        }
        return s
    }

    // MARK: Inspector

    public struct Inspection: Sendable, Equatable {
        public var kind: String
        public var version: String?
        public var variant: String?
        public var timestamp: Date?
        public var notes: [String] = []
    }

    public static func inspect(_ raw: String) -> Inspection? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = s.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: "urn:uuid:", with: "")
        if hex.count == 32, hex.allSatisfy(\.isHexDigit) {
            let bytes = stride(from: 0, to: 32, by: 2).map { UInt8(hex[hex.index(hex.startIndex, offsetBy: $0)..<hex.index(hex.startIndex, offsetBy: $0 + 2)], radix: 16)! }
            if bytes.allSatisfy({ $0 == 0 }) { return Inspection(kind: "Nil UUID", version: nil, variant: nil, timestamp: nil) }
            if bytes.allSatisfy({ $0 == 0xFF }) { return Inspection(kind: "Max UUID", version: nil, variant: nil, timestamp: nil) }
            let version = Int(bytes[6] >> 4)
            let v = bytes[8]
            let variant = v & 0x80 == 0 ? "NCS (reserved)" : v & 0xC0 == 0x80 ? "RFC 9562 / 4122" : v & 0xE0 == 0xC0 ? "Microsoft (reserved)" : "Future (reserved)"
            var i = Inspection(kind: "UUID", version: "\(version)", variant: variant, timestamp: nil)
            switch version {
            case 1, 6:
                var t: UInt64
                if version == 1 {
                    let low = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
                    let mid = UInt64(bytes[4]) << 8 | UInt64(bytes[5])
                    let high = UInt64(bytes[6] & 0x0F) << 8 | UInt64(bytes[7])
                    t = high << 48 | mid << 32 | low
                } else {
                    t = 0
                    for k in 0..<6 { t = t << 8 | UInt64(bytes[k]) }
                    t = t << 12 | UInt64(bytes[6] & 0x0F) << 8 | UInt64(bytes[7])
                }
                // 100 ns intervals since 1582-10-15.
                i.timestamp = Date(timeIntervalSince1970: Double(t) / 1e7 - 12_219_292_800)
                i.notes.append(version == 1 ? "Time-based; the last 6 bytes are usually a MAC address." : "Reordered time-based.")
            case 7:
                var ms: UInt64 = 0
                for k in 0..<6 { ms = ms << 8 | UInt64(bytes[k]) }
                i.timestamp = Date(timeIntervalSince1970: Double(ms) / 1000)
                i.notes.append("Time-ordered with millisecond precision; sorts by creation time.")
            case 4: i.notes.append("122 random bits.")
            case 3: i.notes.append("Name-based, MD5.")
            case 5: i.notes.append("Name-based, SHA-1.")
            case 8: i.notes.append("Custom layout.")
            default: break
            }
            return i
        }
        let up = s.uppercased()
        if up.count == 26, up.allSatisfy({ crockford.contains($0) }), let first = up.first, "01234567".contains(first) {
            var ms: UInt64 = 0
            for c in up.prefix(10) { ms = ms * 32 + UInt64(crockford.firstIndex(of: c)!) }
            return Inspection(kind: "ULID", version: nil, variant: nil, timestamp: Date(timeIntervalSince1970: Double(ms) / 1000),
                              notes: ["48-bit millisecond time plus 80 random bits."])
        }
        return nil
    }
}
