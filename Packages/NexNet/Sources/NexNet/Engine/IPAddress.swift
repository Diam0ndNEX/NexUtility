import Foundation
import Darwin

/// An IPv4 or IPv6 address as raw bytes. Parsing and formatting use inet_pton / inet_ntop.
public struct IPAddress: Hashable, Sendable, Comparable, CustomStringConvertible {
    public enum Family: String, Sendable, Codable { case v4 = "IPv4", v6 = "IPv6" }
    public let bytes: [UInt8]

    public var family: Family { bytes.count == 4 ? .v4 : .v6 }

    public init?(bytes: [UInt8]) {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    /// Parses "192.168.1.1", "2001:db8::1", "[2001:db8::1]" and "fe80::1%en0" (zone dropped).
    public init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("["), s.hasSuffix("]") { s = String(s.dropFirst().dropLast()) }
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        var v4 = in_addr()
        if s.contains("."), !s.contains(":"), inet_pton(AF_INET, s, &v4) == 1 {
            self.bytes = withUnsafeBytes(of: &v4) { Array($0) }
            return
        }
        var v6 = in6_addr()
        if s.contains(":"), inet_pton(AF_INET6, s, &v6) == 1 {
            self.bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return
        }
        return nil
    }

    public init(v4 value: UInt32) {
        bytes = [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    /// Host-order value of an IPv4 address.
    public var v4Value: UInt32? {
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    public var description: String {
        if bytes.count == 4 { return bytes.map(String.init).joined(separator: ".") }
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { $0.copyBytes(from: bytes) }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)) != nil else { return "?" }
        return String(cString: buf)
    }

    /// Text usable inside a URL ("[::1]" for IPv6).
    public var urlHost: String { family == .v6 ? "[\(description)]" : description }

    public var isLoopback: Bool { family == .v4 ? bytes[0] == 127 : bytes == [UInt8](repeating: 0, count: 15) + [1] }
    public var isLinkLocal: Bool { family == .v4 ? (bytes[0] == 169 && bytes[1] == 254) : (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) }
    public var isPrivate: Bool {
        switch family {
        case .v4:
            return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168)
                || (bytes[0] == 100 && (64...127).contains(bytes[1])) // CGNAT shared space
        case .v6:
            return bytes[0] & 0xFE == 0xFC // unique local
        }
    }
    /// A global unicast IPv6 address (2000::/3).
    public var isGlobalV6: Bool { family == .v6 && bytes[0] & 0xE0 == 0x20 }
    public var isCGNAT: Bool { family == .v4 && bytes[0] == 100 && (64...127).contains(bytes[1]) }

    /// "4.3.2.1.in-addr.arpa" or the ip6.arpa nibble form, for reverse DNS.
    public var reverseName: String {
        if family == .v4 { return bytes.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa" }
        let nibbles = bytes.flatMap { [String($0 >> 4, radix: 16), String($0 & 0xF, radix: 16)] }
        return nibbles.reversed().joined(separator: ".") + ".ip6.arpa"
    }

    public static func < (a: IPAddress, b: IPAddress) -> Bool {
        if a.bytes.count != b.bytes.count { return a.bytes.count < b.bytes.count }
        return a.bytes.lexicographicallyPrecedes(b.bytes)
    }

    /// sockaddr for this address and port, passed to a closure.
    public func withSockAddr<T>(port: UInt16 = 0, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) rethrows -> T {
        if family == .v4 {
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = port.bigEndian
            withUnsafeMutableBytes(of: &sa.sin_addr) { $0.copyBytes(from: bytes) }
            return try withUnsafePointer(to: &sa) { try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        var sa = sockaddr_in6()
        sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        sa.sin6_family = sa_family_t(AF_INET6)
        sa.sin6_port = port.bigEndian
        withUnsafeMutableBytes(of: &sa.sin6_addr) { $0.copyBytes(from: bytes) }
        return try withUnsafePointer(to: &sa) { try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
    }

    /// Reads an address out of a sockaddr (AF_INET or AF_INET6).
    public init?(sockaddr sa: UnsafePointer<sockaddr>) {
        switch Int32(sa.pointee.sa_family) {
        case AF_INET:
            let b = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) } }
            self.init(bytes: b)
        case AF_INET6:
            let b = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) } }
            self.init(bytes: b)
        default:
            return nil
        }
    }
}

/// An IPv4 subnet (address + prefix length), used by the LAN scanner.
public struct IPv4Subnet: Hashable, Sendable, CustomStringConvertible {
    public let network: UInt32
    public let prefix: Int

    public init(address: IPAddress, prefix: Int) {
        let p = max(0, min(32, prefix))
        self.prefix = p
        let mask: UInt32 = p == 0 ? 0 : ~UInt32(0) << UInt32(32 - p)
        self.network = (address.v4Value ?? 0) & mask
    }

    public init?(address: IPAddress, netmask: IPAddress) {
        guard let m = netmask.v4Value else { return nil }
        // Only contiguous masks.
        let prefix = m.nonzeroBitCount
        guard prefix == 0 || m == ~UInt32(0) << UInt32(32 - prefix) else { return nil }
        self.init(address: address, prefix: prefix)
    }

    /// Parses "192.168.1.0/24".
    public init?(cidr: String) {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let a = IPAddress(String(parts[0])), a.family == .v4, let p = Int(parts[1]), (0...32).contains(p) else { return nil }
        self.init(address: a, prefix: p)
    }

    public var mask: UInt32 { prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix) }
    public var broadcast: UInt32 { network | ~mask }
    public var netmaskAddress: IPAddress { IPAddress(v4: mask) }
    public var broadcastAddress: IPAddress { IPAddress(v4: broadcast) }

    /// Usable host addresses (network and broadcast excluded for prefixes below /31).
    public var hostCount: Int {
        if prefix >= 31 { return prefix == 32 ? 1 : 2 }
        return Int(broadcast - network) - 1
    }

    public func contains(_ a: IPAddress) -> Bool { guard let v = a.v4Value else { return false }; return v & mask == network }

    /// Hosts, capped so a huge subnet (e.g. /16) is scanned around `center` only.
    public func hosts(limit: Int = 1024, around center: IPAddress? = nil) -> [IPAddress] {
        let first: UInt32 = prefix >= 31 ? network : network + 1
        let last: UInt32 = prefix >= 31 ? broadcast : broadcast - 1
        guard last >= first else { return [] }
        let total = Int(last - first) + 1
        if total <= limit { return (first...last).map { IPAddress(v4: $0) } }
        // Large network: take the /22-ish block around the device's own address.
        let c = center?.v4Value ?? first
        let half = UInt32(limit / 2)
        let lo = max(first, c > half ? c - half : first)
        let hi = min(last, lo + UInt32(limit) - 1)
        return (lo...hi).map { IPAddress(v4: $0) }
    }

    public var description: String { "\(IPAddress(v4: network))/\(prefix)" }
}
