import Foundation
import Darwin

/// ICMP / ICMPv6 echo packets and the replies or errors that come back (pure, testable).
public enum ICMPPacket {
    public static let echoRequestV4: UInt8 = 8, echoReplyV4: UInt8 = 0, timeExceededV4: UInt8 = 11, unreachableV4: UInt8 = 3
    public static let echoRequestV6: UInt8 = 128, echoReplyV6: UInt8 = 129, timeExceededV6: UInt8 = 3, unreachableV6: UInt8 = 1

    /// Internet checksum (RFC 1071).
    public static func checksum(_ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count { sum += UInt32(data[i]) << 8 | UInt32(data[i + 1]); i += 2 }
        if i < data.count { sum += UInt32(data[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }

    /// An echo request with `payloadSize` bytes of payload (the first 8 hold a send timestamp marker).
    public static func echoRequest(v6: Bool, identifier: UInt16, sequence: UInt16, payloadSize: Int) -> [UInt8] {
        var p: [UInt8] = [v6 ? echoRequestV6 : echoRequestV4, 0, 0, 0,
                          UInt8(identifier >> 8), UInt8(identifier & 0xFF), UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        let size = max(0, min(payloadSize, 65_000))
        p.reserveCapacity(8 + size)
        for i in 0..<size { p.append(UInt8(truncatingIfNeeded: 0x20 + i % 0x5F)) }
        // The kernel fills the ICMPv6 checksum; IPv4 needs ours.
        if !v6 {
            let c = checksum(p)
            p[2] = UInt8(c >> 8); p[3] = UInt8(c & 0xFF)
        }
        return p
    }

    public enum Kind: Equatable, Sendable {
        case echoReply
        case timeExceeded
        case unreachable(code: UInt8)
        case other(type: UInt8)
    }

    /// What a received datagram means for us.
    public struct Parsed: Equatable, Sendable {
        public var kind: Kind
        /// Identifier and sequence of *our* echo request (from the reply, or quoted inside an error).
        public var identifier: UInt16
        public var sequence: UInt16
        /// For UDP probes quoted in an error: the destination port of the original datagram.
        public var quotedUDPPort: UInt16?
        public var ttl: UInt8?
    }

    /// Parses an IPv4 datagram (Darwin delivers the IP header on ICMP datagram sockets, but accept bare ICMP too).
    public static func parseV4(_ data: [UInt8]) -> Parsed? {
        var icmp = data[...]
        var ttl: UInt8?
        if data.count >= 20, data[0] >> 4 == 4 {
            let ihl = Int(data[0] & 0x0F) * 4
            guard ihl >= 20, data.count >= ihl + 8 else { return nil }
            ttl = data[8]
            icmp = data[ihl...]
        }
        guard icmp.count >= 8 else { return nil }
        let b = Array(icmp)
        switch b[0] {
        case echoReplyV4:
            return Parsed(kind: .echoReply, identifier: u16(b, 4), sequence: u16(b, 6), ttl: ttl)
        case timeExceededV4, unreachableV4:
            // 8-byte ICMP header, then the original IP header and the first 8 bytes of its payload.
            let inner = Array(b[8...])
            guard inner.count >= 20, inner[0] >> 4 == 4 else { return nil }
            let ihl = Int(inner[0] & 0x0F) * 4
            guard inner.count >= ihl + 8 else { return nil }
            let proto = inner[9]
            let kind: Kind = b[0] == timeExceededV4 ? .timeExceeded : .unreachable(code: b[1])
            if proto == UInt8(IPPROTO_ICMP) {
                return Parsed(kind: kind, identifier: u16(inner, ihl + 4), sequence: u16(inner, ihl + 6), ttl: ttl)
            }
            if proto == UInt8(IPPROTO_UDP) {
                return Parsed(kind: kind, identifier: u16(inner, ihl), sequence: 0, quotedUDPPort: u16(inner, ihl + 2), ttl: ttl)
            }
            return nil
        default:
            return Parsed(kind: .other(type: b[0]), identifier: 0, sequence: 0, ttl: ttl)
        }
    }

    /// Parses an ICMPv6 message (no IP header on Darwin datagram sockets).
    public static func parseV6(_ data: [UInt8]) -> Parsed? {
        guard data.count >= 8 else { return nil }
        switch data[0] {
        case echoReplyV6:
            return Parsed(kind: .echoReply, identifier: u16(data, 4), sequence: u16(data, 6))
        case timeExceededV6, unreachableV6:
            // 8-byte header, then the original IPv6 header (40 bytes) and its payload.
            guard data.count >= 8 + 40 + 8 else { return nil }
            let next = data[8 + 6]
            let o = 8 + 40
            let kind: Kind = data[0] == timeExceededV6 ? .timeExceeded : .unreachable(code: data[1])
            if next == UInt8(IPPROTO_ICMPV6) { return Parsed(kind: kind, identifier: u16(data, o + 4), sequence: u16(data, o + 6)) }
            if next == UInt8(IPPROTO_UDP) { return Parsed(kind: kind, identifier: u16(data, o), sequence: 0, quotedUDPPort: u16(data, o + 2)) }
            return nil
        default:
            return Parsed(kind: .other(type: data[0]), identifier: 0, sequence: 0)
        }
    }

    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }

    /// Plain-words text for an ICMP unreachable code.
    public static func unreachableText(code: UInt8, v6: Bool) -> String {
        if v6 {
            switch code {
            case 0: return "No route to destination"
            case 1: return "Administratively prohibited"
            case 3: return "Address unreachable"
            case 4: return "Port unreachable"
            default: return "Destination unreachable (code \(code))"
            }
        }
        switch code {
        case 0: return "Network unreachable"
        case 1: return "Host unreachable"
        case 3: return "Port unreachable"
        case 9, 10, 13: return "Administratively prohibited"
        default: return "Destination unreachable (code \(code))"
        }
    }
}

/// An unprivileged ICMP datagram socket (the SimplePing approach). Works without root on iOS and macOS.
/// Thread-safe for one sender and one receiver; receive with a timeout via poll().
public final class ICMPSocket: @unchecked Sendable {
    public let family: IPAddress.Family
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    public init(family: IPAddress.Family) throws {
        self.family = family
        let fd = family == .v4 ? socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP) : socket(AF_INET6, SOCK_DGRAM, IPPROTO_ICMPV6)
        guard fd >= 0 else { throw NetError.posix(errno, "Couldn't open an ICMP socket") }
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        if family == .v6 {
            // Deliver hop limit info is not needed; make sure errors (time exceeded) are delivered.
            var filterAll = [UInt32](repeating: 0, count: 8) // ICMP6_FILTER_SETPASSALL
            setsockopt(fd, IPPROTO_ICMPV6, 18 /* ICMP6_FILTER */, &filterAll, socklen_t(32))
        }
    }

    deinit { close() }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        Darwin.close(fd)
    }

    /// Sets the TTL / hop limit for the next packets.
    public func setTTL(_ ttl: Int) {
        var v = Int32(ttl)
        if family == .v4 { setsockopt(fd, IPPROTO_IP, IP_TTL, &v, socklen_t(MemoryLayout<Int32>.size)) }
        else { setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &v, socklen_t(MemoryLayout<Int32>.size)) }
    }

    /// Sets "don't fragment" (IPv4 IP_DONTFRAG / IPv6 IPV6_DONTFRAG) for path MTU tests.
    public func setDontFragment() {
        var on: Int32 = 1
        if family == .v4 { setsockopt(fd, IPPROTO_IP, 28 /* IP_DONTFRAG */, &on, socklen_t(4)) }
        else { setsockopt(fd, IPPROTO_IPV6, 62 /* IPV6_DONTFRAG */, &on, socklen_t(4)) }
    }

    public func send(_ packet: [UInt8], to address: IPAddress) throws {
        let n = address.withSockAddr { sa, len in packet.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
        if n < 0 { throw NetError.posix(errno, "Sending failed") }
    }

    /// Waits up to `timeout` seconds for a datagram. nil on timeout.
    public func receive(timeout: TimeInterval) -> (data: [UInt8], from: IPAddress?)? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ms = Int32(max(0, timeout) * 1000)
        let r = poll(&pfd, 1, ms)
        guard r > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 65_536)
        var storage = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let n = withUnsafeMutablePointer(to: &storage) { sp in
            sp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                buf.withUnsafeMutableBytes { recvfrom(fd, $0.baseAddress, $0.count, 0, sa, &len) }
            }
        }
        guard n > 0 else { return nil }
        let from = withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { IPAddress(sockaddr: $0) } }
        return (Array(buf[0..<n]), from)
    }

    public func parse(_ data: [UInt8]) -> ICMPPacket.Parsed? {
        family == .v4 ? ICMPPacket.parseV4(data) : ICMPPacket.parseV6(data)
    }
}

/// A UDP socket used for UDP traceroute probes (replies arrive on the ICMP socket).
final class UDPProbeSocket: @unchecked Sendable {
    private let fd: Int32
    let family: IPAddress.Family
    init(family: IPAddress.Family) throws {
        self.family = family
        fd = socket(family == .v4 ? AF_INET : AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw NetError.posix(errno, "Couldn't open a UDP socket") }
    }
    deinit { close(fd) }
    func setTTL(_ ttl: Int) {
        var v = Int32(ttl)
        if family == .v4 { setsockopt(fd, IPPROTO_IP, IP_TTL, &v, socklen_t(4)) }
        else { setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &v, socklen_t(4)) }
    }
    /// Local source port (bound on first send).
    var localPort: UInt16 {
        var storage = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return withUnsafePointer(to: &storage) { p -> UInt16 in
            p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
        }
    }
    func send(_ bytes: [UInt8], to address: IPAddress, port: UInt16) throws {
        let n = address.withSockAddr(port: port) { sa, len in bytes.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
        if n < 0 { throw NetError.posix(errno, "Sending failed") }
    }
}
