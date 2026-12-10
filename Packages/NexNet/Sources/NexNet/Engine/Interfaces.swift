import Foundation
import Darwin
import Network
import Observation

/// One network interface address from getifaddrs.
public struct InterfaceAddress: Hashable, Sendable, Identifiable {
    public var id: String { "\(name)-\(address)" }
    public let name: String
    public let address: IPAddress
    public let netmask: IPAddress?
    public let isUp: Bool
    public let isLoopback: Bool

    public var kind: InterfaceKind { InterfaceKind(name: name) }
    public var prefixLength: Int? {
        guard let m = netmask else { return nil }
        return m.bytes.reduce(0) { $0 + $1.nonzeroBitCount }
    }
}

public enum InterfaceKind: String, Sendable, Codable {
    case wifi = "Wi-Fi", cellular = "Cellular", wired = "Ethernet", vpn = "VPN", loopback = "Loopback", hotspot = "Hotspot", other = "Other"

    /// iOS interface names: en0 Wi-Fi, pdp_ip* cellular, utun/ipsec/ppp VPN, bridge100 Personal Hotspot,
    /// en1+ usually a wired adapter, awdl/llw/anpi system links (other).
    public init(name: String) {
        if name == "en0" { self = .wifi }
        else if name.hasPrefix("pdp_ip") { self = .cellular }
        else if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("tun") || name.hasPrefix("tap") { self = .vpn }
        else if name.hasPrefix("lo") { self = .loopback }
        else if name.hasPrefix("bridge") { self = .hotspot }
        else if name.hasPrefix("en") { self = .wired }
        else { self = .other }
    }
}

/// Byte counters per interface (since boot). iOS keeps them as 32-bit values that wrap at 4 GiB.
public struct InterfaceCounters: Sendable, Equatable {
    public let name: String
    public let received: UInt32
    public let sent: UInt32
}

public enum Interfaces {
    public static func addresses() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        var out: [InterfaceAddress] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            guard let sa = ifa.pointee.ifa_addr, let ip = IPAddress(sockaddr: sa) else { continue }
            let flags = Int32(ifa.pointee.ifa_flags)
            let mask = ifa.pointee.ifa_netmask.flatMap { m -> IPAddress? in
                // Netmask sockaddrs can be short; copy into a full-size sockaddr_storage first.
                var storage = sockaddr_storage()
                let len = Int(m.pointee.sa_len)
                withUnsafeMutableBytes(of: &storage) { dst in
                    let src = UnsafeRawBufferPointer(start: m, count: Swift.min(Swift.max(len, 0), MemoryLayout<sockaddr_storage>.size))
                    dst.copyBytes(from: src)
                }
                storage.ss_family = sa.pointee.sa_family
                return withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { IPAddress(sockaddr: $0) } }
            }
            out.append(InterfaceAddress(name: String(cString: ifa.pointee.ifa_name), address: ip, netmask: mask,
                                        isUp: flags & IFF_UP != 0 && flags & IFF_RUNNING != 0,
                                        isLoopback: flags & IFF_LOOPBACK != 0))
        }
        return out
    }

    /// Byte counters for every link-level interface.
    public static func counters() -> [InterfaceCounters] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }
        var out: [InterfaceCounters] = []
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            guard let sa = ifa.pointee.ifa_addr, Int32(sa.pointee.sa_family) == AF_LINK, let raw = ifa.pointee.ifa_data else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            out.append(InterfaceCounters(name: String(cString: ifa.pointee.ifa_name), received: data.ifi_ibytes, sent: data.ifi_obytes))
        }
        return out
    }

    /// The Wi-Fi (en0) IPv4 address and subnet, used by the LAN scanner.
    public static func wifiIPv4() -> InterfaceAddress? {
        let all = addresses().filter { $0.address.family == .v4 && $0.isUp && !$0.isLoopback }
        return all.first { $0.name == "en0" } ?? all.first { $0.kind == .wired } ?? all.first { $0.kind == .hotspot }
    }

    /// Default IPv4 gateway from the routing table (sysctl NET_RT_FLAGS). nil when iOS refuses.
    public static func defaultGatewayV4() -> IPAddress? {
        // Constants from <net/route.h>, which the iOS SDK doesn't ship.
        let CTL_NET: Int32 = 4, PF_ROUTE: Int32 = 17, NET_RT_FLAGS: Int32 = 2, RTF_GATEWAY: Int32 = 0x2
        let RTA_DST: Int32 = 0x1, RTA_GATEWAY: Int32 = 0x2
        let headerSize = 92 // sizeof(struct rt_msghdr) on arm64
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_GATEWAY]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }
        var offset = 0
        while offset + headerSize <= len {
            let msgLen = Int(UInt16(buf[offset]) | UInt16(buf[offset + 1]) << 8)
            guard msgLen > 0, offset + msgLen <= len else { break }
            let addrs = buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 12, as: Int32.self) }
            var sp = offset + headerSize
            var dst: IPAddress?
            var gw: IPAddress?
            for bit in 0..<8 {
                let flag: Int32 = 1 << bit
                guard addrs & flag != 0 else { continue }
                guard sp < offset + msgLen else { break }
                let saLen = Int(buf[sp])
                let family = Int32(buf[sp + 1])
                if family == AF_INET, saLen >= 8, sp + 8 <= len {
                    let ip = IPAddress(bytes: Array(buf[(sp + 4)..<(sp + 8)]))
                    if flag == RTA_DST { dst = ip } else if flag == RTA_GATEWAY { gw = ip }
                } else if flag == RTA_DST, family == AF_INET || saLen == 0 {
                    dst = IPAddress(v4: 0)
                }
                // Each sockaddr is padded to 4 bytes (a zero length still takes 4).
                sp += saLen == 0 ? 4 : (saLen + 3) & ~3
            }
            if let gw, dst == nil || dst?.v4Value == 0, gw.v4Value != 0 { return gw }
            offset += msgLen
        }
        return nil
    }
}

/// What NWPathMonitor says about the current connection.
public struct PathSnapshot: Sendable, Equatable {
    public var satisfied: Bool
    public var interfaces: [InterfaceKind]
    public var isExpensive: Bool
    public var isConstrained: Bool
    public var supportsIPv4: Bool
    public var supportsIPv6: Bool
    public var supportsDNS: Bool
    public var vpnActive: Bool

    public var primary: InterfaceKind? { interfaces.first { $0 != .vpn && $0 != .other && $0 != .loopback } ?? interfaces.first }
    public var summary: String {
        guard satisfied else { return "Offline" }
        var s = primary?.rawValue ?? "Connected"
        if vpnActive { s += " + VPN" }
        return s
    }

    public static let offline = PathSnapshot(satisfied: false, interfaces: [], isExpensive: false, isConstrained: false,
                                             supportsIPv4: false, supportsIPv6: false, supportsDNS: false, vpnActive: false)

    public init(satisfied: Bool, interfaces: [InterfaceKind], isExpensive: Bool, isConstrained: Bool,
                supportsIPv4: Bool, supportsIPv6: Bool, supportsDNS: Bool, vpnActive: Bool) {
        self.satisfied = satisfied; self.interfaces = interfaces; self.isExpensive = isExpensive; self.isConstrained = isConstrained
        self.supportsIPv4 = supportsIPv4; self.supportsIPv6 = supportsIPv6; self.supportsDNS = supportsDNS; self.vpnActive = vpnActive
    }

    init(_ path: NWPath) {
        let kinds: [InterfaceKind] = path.availableInterfaces.map { i in
            switch i.type {
            case .wifi: .wifi
            case .cellular: .cellular
            case .wiredEthernet: .wired
            case .loopback: .loopback
            default: InterfaceKind(name: i.name)
            }
        }
        let vpnByName = path.availableInterfaces.contains { InterfaceKind(name: $0.name) == .vpn }
        let vpnByStatus = Interfaces.addresses().contains { $0.kind == .vpn && $0.isUp && ($0.address.family == .v4 || $0.address.isGlobalV6) }
        self.init(satisfied: path.status == .satisfied, interfaces: kinds, isExpensive: path.isExpensive, isConstrained: path.isConstrained,
                  supportsIPv4: path.supportsIPv4, supportsIPv6: path.supportsIPv6, supportsDNS: path.supportsDNS,
                  vpnActive: vpnByName || vpnByStatus)
    }

    /// The current path, read once.
    public static func current() async -> PathSnapshot {
        await withCheckedContinuation { cont in
            let monitor = NWPathMonitor()
            let once = OnceFlag()
            monitor.pathUpdateHandler = { path in
                guard once.set() else { return }
                monitor.cancel()
                cont.resume(returning: PathSnapshot(path))
            }
            monitor.start(queue: DispatchQueue(label: "nexnet.path"))
        }
    }
}

/// A thread-safe "first time only" flag.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    /// True the first time only.
    func set() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return done }
}

/// Live path updates for views (Wi-Fi/cellular/VPN badges).
@MainActor
@Observable
public final class PathWatcher {
    public static let shared = PathWatcher()
    public private(set) var path: PathSnapshot = .offline
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            let snap = PathSnapshot(p)
            Task { @MainActor in self?.path = snap }
        }
        monitor.start(queue: DispatchQueue(label: "nexnet.pathwatcher"))
    }
}
