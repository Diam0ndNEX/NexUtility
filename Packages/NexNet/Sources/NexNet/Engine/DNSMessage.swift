import Foundation

/// DNS record types the lookup tool supports.
public enum DNSRecordType: UInt16, CaseIterable, Codable, Sendable, Identifiable {
    case A = 1, NS = 2, CNAME = 5, SOA = 6, PTR = 12, MX = 15, TXT = 16, AAAA = 28, SRV = 33, NAPTR = 35, DS = 43,
         RRSIG = 46, NSEC = 47, DNSKEY = 48, SVCB = 64, HTTPS = 65, CAA = 257, OPT = 41, ANY = 255
    public var id: UInt16 { rawValue }
    public var name: String { "\(self)" }
    /// Types offered in the picker (OPT, RRSIG, NSEC and ANY are protocol plumbing).
    public static let lookupTypes: [DNSRecordType] = [.A, .AAAA, .CNAME, .MX, .TXT, .NS, .SOA, .SRV, .CAA, .PTR, .HTTPS, .SVCB, .DNSKEY, .DS, .NAPTR]
    public static func named(_ s: String) -> DNSRecordType? { allCases.first { $0.name.caseInsensitiveCompare(s) == .orderedSame } }
}

public enum DNSResponseCode: UInt8, Sendable {
    case noError = 0, formErr = 1, servFail = 2, nxDomain = 3, notImp = 4, refused = 5
    public var text: String {
        switch self {
        case .noError: "No error"
        case .formErr: "Format error"
        case .servFail: "Server failure (SERVFAIL)"
        case .nxDomain: "Domain doesn't exist (NXDOMAIN)"
        case .notImp: "Not implemented"
        case .refused: "Refused by the server"
        }
    }
}

public struct DNSRecord: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { "\(name)|\(type)|\(value)" }
    public let name: String
    public let typeCode: UInt16
    public let ttl: UInt32
    /// Human-readable data ("10 mail.example.com.", "\"v=spf1 …\"").
    public let value: String
    /// Raw rdata (kept for A/AAAA and comparisons).
    public let rdata: [UInt8]

    public var type: DNSRecordType? { DNSRecordType(rawValue: typeCode) }
    public var typeName: String { type?.name ?? "TYPE\(typeCode)" }
}

/// A decoded DNS message.
public struct DNSMessage: Sendable, Equatable {
    public var id: UInt16
    public var isResponse: Bool
    public var truncated: Bool
    public var recursionAvailable: Bool
    /// Authenticated Data: the (validating) resolver checked DNSSEC signatures.
    public var authenticatedData: Bool
    public var rcode: UInt8
    public var questions: [(name: String, type: UInt16)]
    public var answers: [DNSRecord]
    public var authority: [DNSRecord]
    public var additional: [DNSRecord]

    public var responseCode: DNSResponseCode? { DNSResponseCode(rawValue: rcode) }

    public static func == (a: DNSMessage, b: DNSMessage) -> Bool {
        a.id == b.id && a.rcode == b.rcode && a.answers == b.answers && a.authority == b.authority
    }
}

public struct DNSParseError: Error, Equatable { public let reason: String }

/// DNS wire format (RFC 1035 + EDNS0). Pure functions, fully unit-tested.
public enum DNSWire {
    /// Builds a query. `dnssecOK` sets the DO bit so validating resolvers return the AD flag and signatures.
    public static func query(name: String, type: UInt16, id: UInt16 = UInt16.random(in: 0...UInt16.max),
                             recursionDesired: Bool = true, dnssecOK: Bool = true, udpSize: UInt16 = 1232) throws -> [UInt8] {
        var b: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), recursionDesired ? 0x01 : 0x00, 0x20 /* AD wanted */,
                          0, 1, 0, 0, 0, 0, 0, 1]
        b += try encodeName(name)
        b += [UInt8(type >> 8), UInt8(type & 0xFF), 0, 1]
        // OPT pseudo-record.
        b += [0, 0, 41, UInt8(udpSize >> 8), UInt8(udpSize & 0xFF), 0, 0, dnssecOK ? 0x80 : 0, 0, 0, 0]
        return b
    }

    public static func encodeName(_ name: String) throws -> [UInt8] {
        var n = name.trimmingCharacters(in: .whitespaces)
        if n.hasSuffix(".") { n.removeLast() }
        var out: [UInt8] = []
        if n.isEmpty { return [0] }
        for label in n.split(separator: ".", omittingEmptySubsequences: false) {
            let bytes = Array(label.utf8)
            guard !bytes.isEmpty else { throw DNSParseError(reason: "Empty label in \(name)") }
            guard bytes.count <= 63 else { throw DNSParseError(reason: "A part of the name is longer than 63 characters") }
            out.append(UInt8(bytes.count))
            out += bytes
        }
        out.append(0)
        guard out.count <= 255 else { throw DNSParseError(reason: "The name is longer than 255 characters") }
        return out
    }

    public static func parse(_ data: [UInt8]) throws -> DNSMessage {
        guard data.count >= 12 else { throw DNSParseError(reason: "Reply too short") }
        var r = Reader(data: data, offset: 12)
        let qd = Int(u16(data, 4)), an = Int(u16(data, 6)), ns = Int(u16(data, 8)), ar = Int(u16(data, 10))
        var questions: [(name: String, type: UInt16)] = []
        for _ in 0..<qd {
            let n = try r.name()
            let t = try r.u16()
            _ = try r.u16()
            questions.append((n, t))
        }
        func records(_ count: Int) throws -> [DNSRecord] {
            var out: [DNSRecord] = []
            for _ in 0..<count { out.append(try r.record()) }
            return out
        }
        let answers = try records(an)
        let authority = try records(ns)
        // Some servers send broken additional sections; they never matter for us.
        let additional = (try? records(ar)) ?? []
        return DNSMessage(id: u16(data, 0), isResponse: data[2] & 0x80 != 0, truncated: data[2] & 0x02 != 0,
                          recursionAvailable: data[3] & 0x80 != 0, authenticatedData: data[3] & 0x20 != 0,
                          rcode: data[3] & 0x0F, questions: questions, answers: answers, authority: authority, additional: additional)
    }

    static func u16(_ d: [UInt8], _ i: Int) -> UInt16 { UInt16(d[i]) << 8 | UInt16(d[i + 1]) }

    struct Reader {
        let data: [UInt8]
        var offset: Int

        mutating func u8() throws -> UInt8 {
            guard offset < data.count else { throw DNSParseError(reason: "Reply cut short") }
            defer { offset += 1 }
            return data[offset]
        }
        mutating func u16() throws -> UInt16 {
            guard offset + 2 <= data.count else { throw DNSParseError(reason: "Reply cut short") }
            defer { offset += 2 }
            return DNSWire.u16(data, offset)
        }
        mutating func u32() throws -> UInt32 {
            guard offset + 4 <= data.count else { throw DNSParseError(reason: "Reply cut short") }
            defer { offset += 4 }
            return UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16 | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
        }
        mutating func bytes(_ n: Int) throws -> [UInt8] {
            guard n >= 0, offset + n <= data.count else { throw DNSParseError(reason: "Reply cut short") }
            defer { offset += n }
            return Array(data[offset..<(offset + n)])
        }

        /// A (possibly compressed) name, returned with a trailing dot.
        mutating func name() throws -> String {
            var labels: [String] = []
            var pos = offset
            var jumped = false
            var hops = 0
            while true {
                guard pos < data.count else { throw DNSParseError(reason: "Name runs past the end") }
                let len = Int(data[pos])
                if len == 0 { pos += 1; break }
                if len & 0xC0 == 0xC0 {
                    guard pos + 1 < data.count else { throw DNSParseError(reason: "Bad compression pointer") }
                    let target = (len & 0x3F) << 8 | Int(data[pos + 1])
                    if !jumped { offset = pos + 2 }
                    jumped = true
                    hops += 1
                    guard hops < 64, target < data.count else { throw DNSParseError(reason: "Compression loop") }
                    pos = target
                    continue
                }
                guard len <= 63, pos + 1 + len <= data.count else { throw DNSParseError(reason: "Bad label") }
                labels.append(DNSWire.labelText(Array(data[(pos + 1)...(pos + len)])))
                pos += 1 + len
            }
            if !jumped { offset = pos }
            return labels.isEmpty ? "." : labels.joined(separator: ".") + "."
        }

        mutating func record() throws -> DNSRecord {
            let n = try name()
            let type = try u16()
            _ = try u16() // class (or UDP size for OPT)
            let ttl = try u32()
            let len = Int(try u16())
            let start = offset
            guard start + len <= data.count else { throw DNSParseError(reason: "Record data cut short") }
            let rdata = Array(data[start..<(start + len)])
            let value = (try? DNSWire.rdataText(type: type, message: data, start: start, length: len)) ?? DNSWire.hex(rdata)
            offset = start + len
            return DNSRecord(name: n, typeCode: type, ttl: ttl, value: value, rdata: rdata)
        }
    }

    static func labelText(_ bytes: [UInt8]) -> String {
        var s = ""
        for b in bytes {
            if b == UInt8(ascii: ".") || b == UInt8(ascii: "\\") { s += "\\" + String(UnicodeScalar(b)) }
            else if b > 0x20 && b < 0x7F { s.append(Character(UnicodeScalar(b))) }
            else { s += String(format: "\\%03d", b) }
        }
        return s
    }

    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

    /// Human-readable rdata. Names inside rdata may be compressed, so the whole message is needed.
    static func rdataText(type: UInt16, message: [UInt8], start: Int, length: Int) throws -> String {
        var r = Reader(data: message, offset: start)
        let end = start + length
        func characterStrings() throws -> [String] {
            var parts: [String] = []
            while r.offset < end {
                let l = Int(try r.u8())
                let bytes = try r.bytes(l)
                parts.append(String(decoding: bytes, as: UTF8.self))
            }
            return parts
        }
        switch DNSRecordType(rawValue: type) {
        case .A:
            guard length == 4 else { throw DNSParseError(reason: "Bad A") }
            return IPAddress(bytes: try r.bytes(4))!.description
        case .AAAA:
            guard length == 16 else { throw DNSParseError(reason: "Bad AAAA") }
            return IPAddress(bytes: try r.bytes(16))!.description
        case .NS, .CNAME, .PTR:
            return try r.name()
        case .MX:
            let pref = try r.u16()
            return "\(pref) \(try r.name())"
        case .TXT:
            return try characterStrings().map { "\"\($0)\"" }.joined(separator: " ")
        case .SOA:
            let mname = try r.name(), rname = try r.name()
            let serial = try r.u32(), refresh = try r.u32(), retry = try r.u32(), expire = try r.u32(), minimum = try r.u32()
            return "\(mname) \(rname) \(serial) \(refresh) \(retry) \(expire) \(minimum)"
        case .SRV:
            let prio = try r.u16(), weight = try r.u16(), port = try r.u16()
            return "\(prio) \(weight) \(port) \(try r.name())"
        case .CAA:
            let flags = try r.u8()
            let tagLen = Int(try r.u8())
            let tag = String(decoding: try r.bytes(tagLen), as: UTF8.self)
            let value = String(decoding: try r.bytes(end - r.offset), as: UTF8.self)
            return "\(flags) \(tag) \"\(value)\""
        case .DS:
            let tag = try r.u16(), alg = try r.u8(), dt = try r.u8()
            return "\(tag) \(alg) \(dt) \(hex(try r.bytes(end - r.offset)).uppercased())"
        case .DNSKEY:
            let flags = try r.u16(), proto = try r.u8(), alg = try r.u8()
            let key = Data(try r.bytes(end - r.offset)).base64EncodedString()
            let role = flags & 0x0001 != 0 ? " (KSK)" : flags & 0x0100 != 0 ? " (ZSK)" : ""
            return "\(flags) \(proto) \(alg) \(key.prefix(44))…\(role)"
        case .RRSIG:
            let covered = try r.u16()
            let alg = try r.u8()
            let labels = try r.u8()
            _ = try r.u32() // original TTL
            let exp = try r.u32()
            _ = try r.u32() // inception
            let tag = try r.u16()
            let signer = try r.name()
            let typeName = DNSRecordType(rawValue: covered)?.name ?? "TYPE\(covered)"
            let expDate = Date(timeIntervalSince1970: TimeInterval(exp))
            return "\(typeName) alg \(alg) labels \(labels) key \(tag) \(signer) expires \(NetFormat.iso.string(from: expDate))"
        case .SVCB, .HTTPS:
            let prio = try r.u16()
            let target = try r.name()
            var params: [String] = []
            while r.offset + 4 <= end {
                let key = try r.u16()
                let l = Int(try r.u16())
                let v = try r.bytes(l)
                params.append(svcParam(key: key, value: v))
            }
            return ([String(prio), target] + params).joined(separator: " ")
        case .NAPTR:
            let order = try r.u16(), pref = try r.u16()
            var s: [String] = []
            for _ in 0..<3 { let l = Int(try r.u8()); s.append("\"" + String(decoding: try r.bytes(l), as: UTF8.self) + "\"") }
            return "\(order) \(pref) \(s.joined(separator: " ")) \(try r.name())"
        default:
            return "\\# \(length) \(hex(Array(message[start..<end])))"
        }
    }

    static func svcParam(key: UInt16, value v: [UInt8]) -> String {
        switch key {
        case 1: // alpn
            var ids: [String] = []
            var i = 0
            while i < v.count { let l = Int(v[i]); guard i + 1 + l <= v.count else { break }; ids.append(String(decoding: v[(i + 1)..<(i + 1 + l)], as: UTF8.self)); i += 1 + l }
            return "alpn=" + ids.joined(separator: ",")
        case 2: return "no-default-alpn"
        case 3: return v.count == 2 ? "port=\(UInt16(v[0]) << 8 | UInt16(v[1]))" : "port=?"
        case 4: return "ipv4hint=" + stride(from: 0, to: v.count - 3, by: 4).compactMap { IPAddress(bytes: Array(v[$0..<($0 + 4)]))?.description }.joined(separator: ",")
        case 5: return "ech=\(Data(v).base64EncodedString().prefix(16))…"
        case 6: return "ipv6hint=" + stride(from: 0, to: v.count - 15, by: 16).compactMap { IPAddress(bytes: Array(v[$0..<($0 + 16)]))?.description }.joined(separator: ",")
        default: return "key\(key)=\(hex(v))"
        }
    }
}
