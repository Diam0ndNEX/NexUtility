import Foundation
import NetworkExtension

/// Public address and network owner as seen from the internet.
public struct PublicIPInfo: Sendable, Equatable {
    public var ip: String
    public var family: IPAddress.Family
    public var country: String?
    public var city: String?
    public var region: String?
    public var org: String?
    public var asn: String?
    public var timezone: String?
    public var colo: String?
    public var warp: Bool = false
}

public enum IPInfoService {
    /// HTTP getter (tests swap it).
    nonisolated(unsafe) public static var get: @Sendable (URL) async throws -> Data = { url in
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.setValue("NexUtility", forHTTPHeaderField: "User-Agent")
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let code = (r as? HTTPURLResponse)?.statusCode, code == 200 else { throw NetError("The lookup service didn't answer.") }
        return d
    }

    /// The public IPv4 or IPv6 address via Cloudflare's trace endpoint on a v4-only or v6-only address.
    public static func publicIP(_ family: IPAddress.Family) async -> PublicIPInfo? {
        let url = family == .v4 ? "https://1.1.1.1/cdn-cgi/trace" : "https://[2606:4700:4700::1111]/cdn-cgi/trace"
        guard let data = try? await get(URL(string: url)!) else { return nil }
        let t = CloudflareTrace.parse(String(decoding: data, as: UTF8.self))
        guard let ip = t["ip"], let parsed = IPAddress(ip), parsed.family == family else { return nil }
        return PublicIPInfo(ip: parsed.description, family: family, country: t["loc"], colo: t["colo"].map { CloudflareTrace.cityName(colo: $0) },
                            warp: t["warp"] == "on")
    }

    /// Adds city, region, organisation and time zone from ipinfo.io (no key needed), else from Team Cymru.
    public static func enrich(_ info: PublicIPInfo) async -> PublicIPInfo {
        var r = info
        if let data = try? await get(URL(string: "https://ipinfo.io/\(info.ip)/json")!), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            r.city = obj["city"] as? String
            r.region = obj["region"] as? String
            r.country = obj["country"] as? String ?? r.country
            r.timezone = obj["timezone"] as? String
            if let org = obj["org"] as? String {
                // "AS8447 A1 Telekom Austria AG"
                let parts = org.split(separator: " ", maxSplits: 1)
                if parts.count == 2, parts[0].hasPrefix("AS") { r.asn = String(parts[0]); r.org = String(parts[1]) } else { r.org = org }
            }
        }
        if r.org == nil, let ip = IPAddress(info.ip), let asn = await ASNLookup.lookup(ip) {
            r.asn = "AS\(asn.asn)"
            r.org = asn.name
            r.country = r.country ?? asn.country
        }
        return r
    }

    /// Wi-Fi network name. Needs the Wi-Fi info entitlement and location permission; nil when either is missing.
    public static func wifiName() async -> String? {
        await withCheckedContinuation { cont in
            NEHotspotNetwork.fetchCurrent { network in cont.resume(returning: network?.ssid) }
        }
    }
}

/// IPv6 readiness checks.
public struct IPv6Report: Sendable {
    public struct Check: Sendable, Identifiable {
        public var id: String { title }
        public let title: String
        public let passed: Bool?
        public let detail: String
    }
    public var checks: [Check]
    /// 0–10 like test-ipv6.com.
    public var score: Int {
        let weights: [String: Int] = ["IPv6 address": 2, "IPv6 DNS records": 1, "IPv6-only site": 4, "Dual-stack site uses IPv6": 2, "IPv6 DNS server": 1]
        return checks.reduce(0) { $0 + (($1.passed ?? false) ? weights[$1.title] ?? 0 : 0) }
    }
    public var summary: String {
        switch score {
        case 9...10: "IPv6 works and is preferred."
        case 5...8: "IPv6 works, with some gaps."
        case 1...4: "IPv6 partly works."
        default: "No IPv6: you're on IPv4 only. That's still fine for everyday use."
        }
    }
}

public enum IPv6Test {
    public static func run() async -> IPv6Report {
        let globals = Interfaces.addresses().filter { $0.address.isGlobalV6 && $0.isUp && $0.kind != .vpn }
        var checks: [IPv6Report.Check] = []
        checks.append(.init(title: "IPv6 address", passed: !globals.isEmpty,
                            detail: globals.isEmpty ? "No global IPv6 address on Wi-Fi or cellular." : globals.map { "\($0.address) (\($0.kind.rawValue))" }.joined(separator: "\n")))

        async let aaaa = DNSClient.query("google.com", type: .AAAA, server: .system, timeout: 3)
        async let v6only = IPInfoService.publicIP(.v6)
        async let dual = dualStackFamily()
        async let v6dns = DNSClient.query("example.com", type: .A, server: .udp("2606:4700:4700::1111"), timeout: 3, dnssec: false)

        let a = await aaaa
        let gotAAAA = a.answers.contains { $0.typeCode == DNSRecordType.AAAA.rawValue }
        checks.append(.init(title: "IPv6 DNS records", passed: gotAAAA, detail: gotAAAA ? "Your DNS returns AAAA (IPv6) records." : "Your DNS returned no AAAA record for google.com."))
        let v6 = await v6only
        checks.append(.init(title: "IPv6-only site", passed: v6 != nil, detail: v6.map { "Reached Cloudflare over IPv6 as \($0.ip)." } ?? "Couldn't reach an IPv6-only address."))
        let d = await dual
        checks.append(.init(title: "Dual-stack site uses IPv6", passed: d.map { $0 == .v6 },
                            detail: d.map { $0 == .v6 ? "Sites with both get IPv6 (preferred)." : "Sites with both get IPv4: IPv6 isn't preferred." } ?? "Couldn't reach the test site."))
        let ns = await v6dns
        checks.append(.init(title: "IPv6 DNS server", passed: ns.ok, detail: ns.ok ? "A DNS server on IPv6 answered in \(NetFormat.ms(ns.ms))." : "DNS servers on IPv6 can't be reached."))
        return IPv6Report(checks: checks)
    }

    /// Which family the system picks for a dual-stack host (Happy Eyeballs).
    static func dualStackFamily() async -> IPAddress.Family? {
        guard let data = try? await IPInfoService.get(URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!) else { return nil }
        let t = CloudflareTrace.parse(String(decoding: data, as: UTF8.self))
        return t["ip"].flatMap(IPAddress.init)?.family
    }
}

/// Bytes moved per interface type since boot, with 32-bit wrap handling for session deltas.
public struct DataUsageSnapshot: Sendable, Equatable {
    public var wifiIn: UInt64 = 0, wifiOut: UInt64 = 0
    public var cellularIn: UInt64 = 0, cellularOut: UInt64 = 0
    public var wiredIn: UInt64 = 0, wiredOut: UInt64 = 0
    public var vpnIn: UInt64 = 0, vpnOut: UInt64 = 0
    public var date = Date()

    public init() {}

    public init(counters: [InterfaceCounters], date: Date = Date()) {
        self.date = date
        for c in counters {
            let i = UInt64(c.received), o = UInt64(c.sent)
            switch InterfaceKind(name: c.name) {
            case .wifi: wifiIn += i; wifiOut += o
            case .cellular: cellularIn += i; cellularOut += o
            case .wired, .hotspot: wiredIn += i; wiredOut += o
            case .vpn: vpnIn += i; vpnOut += o
            default: break
            }
        }
    }

    public static func current() -> DataUsageSnapshot { DataUsageSnapshot(counters: Interfaces.counters()) }

    public var isAllZero: Bool { wifiIn + wifiOut + cellularIn + cellularOut + wiredIn + wiredOut == 0 }

    /// Difference of one 32-bit counter, assuming at most one wrap between readings.
    public static func delta32(_ old: UInt64, _ new: UInt64) -> UInt64 {
        if new >= old { return new - old }
        return (UInt64(UInt32.max) + 1 - old) + new
    }
}

/// Keeps a running total across wraps while the tool is open.
public struct DataUsageSession: Sendable, Equatable {
    public var start: Date
    public var last: DataUsageSnapshot
    public var wifiIn: UInt64 = 0, wifiOut: UInt64 = 0, cellularIn: UInt64 = 0, cellularOut: UInt64 = 0
    public var rateIn: Double = 0, rateOut: Double = 0 // bytes per second (all interfaces)

    public init(start: DataUsageSnapshot) { self.start = start.date; last = start }

    /// Counters are per interface, but iOS sums several pdp_ip interfaces; deltas per group are close enough.
    public mutating func update(_ s: DataUsageSnapshot) {
        let dt = max(0.001, s.date.timeIntervalSince(last.date))
        let wi = DataUsageSnapshot.delta32(last.wifiIn, s.wifiIn), wo = DataUsageSnapshot.delta32(last.wifiOut, s.wifiOut)
        let ci = DataUsageSnapshot.delta32(last.cellularIn, s.cellularIn), co = DataUsageSnapshot.delta32(last.cellularOut, s.cellularOut)
        // Interfaces that disappear (cellular off) make counters drop; treat huge jumps as resets.
        let cap: UInt64 = 10_000_000_000
        wifiIn += wi < cap ? wi : 0; wifiOut += wo < cap ? wo : 0
        cellularIn += ci < cap ? ci : 0; cellularOut += co < cap ? co : 0
        rateIn = Double((wi < cap ? wi : 0) + (ci < cap ? ci : 0)) / dt
        rateOut = Double((wo < cap ? wo : 0) + (co < cap ? co : 0)) / dt
        last = s
    }
}
