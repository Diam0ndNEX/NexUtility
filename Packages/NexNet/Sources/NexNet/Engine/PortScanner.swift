import Foundation

/// Port lists and service names for the port scanner.
public enum PortList {
    /// Most common TCP ports (nmap's top list, trimmed), in order of popularity.
    public static let top100: [UInt16] = [
        80, 23, 443, 21, 22, 25, 3389, 110, 445, 139, 143, 53, 135, 3306, 8080, 1723, 111, 995, 993, 5900,
        1025, 587, 8888, 199, 1720, 465, 548, 113, 81, 6001, 10000, 514, 5060, 179, 1026, 2000, 8443, 8000, 32768, 554,
        26, 1433, 49152, 2001, 515, 8008, 49154, 1027, 5666, 646, 5000, 5631, 631, 49153, 8081, 2049, 88, 79, 5800, 106,
        2121, 1110, 49155, 6000, 513, 990, 5357, 427, 49156, 543, 544, 5101, 144, 7, 389, 8009, 3128, 444, 9999, 5009,
        7070, 5190, 3000, 5432, 1900, 3986, 13, 1029, 9, 5051, 6646, 49157, 1028, 873, 1755, 2717, 4899, 9100, 119, 37,
    ]

    /// Extra ports for the top-1000-style list: common services plus ranges.
    public static var top1000: [UInt16] {
        var set = Set(top100)
        var list = top100
        let extra: [ClosedRange<UInt16>] = [1...1024, 1025...1100, 1433...1434, 1521...1521, 1883...1883, 2082...2083, 2086...2087,
                                            2375...2376, 3000...3001, 3260...3260, 3306...3306, 3389...3389, 4443...4444, 5000...5010,
                                            5222...5223, 5353...5353, 5432...5432, 5555...5555, 5672...5672, 5900...5910, 6379...6379,
                                            6443...6443, 7000...7001, 7547...7547, 8000...8010, 8080...8090, 8123...8123, 8200...8200,
                                            8443...8443, 8883...8883, 8888...8889, 9000...9001, 9090...9091, 9100...9100, 9200...9200,
                                            9443...9443, 10000...10000, 11211...11211, 27017...27017, 32400...32400, 49152...49160, 62078...62078]
        for r in extra { for p in r where !set.contains(p) { set.insert(p); list.append(p) } }
        return list
    }

    /// Parses "20-25,80,443,8000-8100". Throws a readable error for bad input.
    public static func parse(_ text: String, limit: Int = 65_535) throws -> [UInt16] {
        var out: [UInt16] = []
        var seen = Set<UInt16>()
        for raw in text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" || $0.isNewline }) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            guard !part.isEmpty else { continue }
            let bounds = part.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let lo = UInt16(bounds[0]), lo > 0 else { throw NetError("\"\(part)\" isn't a port number (1–65535).") }
            var hi = lo
            if bounds.count == 2 {
                guard let h = UInt16(bounds[1]), h >= lo else { throw NetError("\"\(part)\" isn't a valid range.") }
                hi = h
            }
            for p in lo...hi where !seen.contains(p) {
                seen.insert(p); out.append(p)
                if out.count > limit { throw NetError("That's more than \(limit) ports.") }
            }
        }
        guard !out.isEmpty else { throw NetError("Enter ports like 22, 80, 443 or 8000-8100.") }
        return out
    }

    public static let services: [UInt16: String] = [
        7: "echo", 9: "discard", 13: "daytime", 20: "ftp-data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 37: "time",
        53: "DNS", 67: "DHCP", 69: "TFTP", 79: "finger", 80: "HTTP", 81: "HTTP alt", 88: "Kerberos", 106: "pop3pw", 110: "POP3",
        111: "RPC", 113: "ident", 119: "NNTP", 123: "NTP", 135: "MS RPC", 137: "NetBIOS", 139: "NetBIOS/SMB", 143: "IMAP",
        161: "SNMP", 179: "BGP", 389: "LDAP", 427: "SLP", 443: "HTTPS", 444: "SNPP", 445: "SMB", 465: "SMTPS", 500: "IKE",
        513: "rlogin", 514: "rsh/syslog", 515: "LPD printer", 543: "klogin", 544: "kshell", 548: "AFP", 554: "RTSP",
        587: "SMTP submission", 631: "IPP printer", 636: "LDAPS", 646: "LDP", 873: "rsync", 990: "FTPS", 993: "IMAPS",
        995: "POP3S", 1080: "SOCKS", 1194: "OpenVPN", 1433: "SQL Server", 1521: "Oracle", 1701: "L2TP", 1723: "PPTP",
        1755: "MMS", 1883: "MQTT", 1900: "UPnP", 2049: "NFS", 2082: "cPanel", 2083: "cPanel SSL", 2375: "Docker",
        2376: "Docker TLS", 3000: "Dev server", 3128: "Squid proxy", 3260: "iSCSI", 3306: "MySQL", 3389: "Remote Desktop",
        3689: "DAAP (iTunes)", 4899: "Radmin", 5000: "UPnP/AirPlay/Synology", 5001: "Synology HTTPS", 5060: "SIP", 5222: "XMPP",
        5353: "mDNS", 5432: "PostgreSQL", 5555: "ADB", 5672: "AMQP", 5800: "VNC web", 5900: "VNC", 6000: "X11",
        6379: "Redis", 6443: "Kubernetes", 7000: "AirPlay", 7547: "TR-069", 8000: "HTTP alt", 8008: "HTTP alt", 8009: "Chromecast/AJP",
        8080: "HTTP proxy", 8081: "HTTP alt", 8123: "Home Assistant", 8200: "DLNA", 8443: "HTTPS alt", 8883: "MQTT TLS",
        8888: "HTTP alt", 9000: "Portainer/PHP-FPM", 9090: "Cockpit", 9100: "JetDirect printer", 9200: "Elasticsearch",
        10000: "Webmin", 11211: "Memcached", 27017: "MongoDB", 32400: "Plex", 49152: "UPnP", 62078: "iPhone sync (lockdown)",
    ]

    public static func service(_ port: UInt16) -> String? { services[port] }
}

public struct PortScanOptions: Codable, Sendable, Equatable {
    public enum Preset: String, CaseIterable, Codable, Sendable, Identifiable {
        case top100, top1000, all, custom
        public var id: String { rawValue }
        public var title: String {
            switch self { case .top100: "Top 100"; case .top1000: "Top 1000"; case .all: "All 65535"; case .custom: "Custom" }
        }
    }
    public var host = ""
    public var preset: Preset = .top100
    public var custom = "22,80,443,8000-8100"
    public var timeout = 1.5
    public var concurrency = 64
    public var grabBanners = true
    public var showClosed = false
    public init() {}

    public func ports() throws -> [UInt16] {
        switch preset {
        case .top100: return PortList.top100
        case .top1000: return PortList.top1000
        case .all: return Array(1...65_535)
        case .custom: return try PortList.parse(custom)
        }
    }
}

public struct PortResult: Sendable, Identifiable, Equatable, Codable {
    public enum State: String, Sendable, Codable { case open = "Open", closed = "Closed", filtered = "Filtered" }
    public var id: UInt16 { port }
    public let port: UInt16
    public let state: State
    public let ms: Double?
    public var banner: String?
    public var service: String? { PortList.service(port) }
}

public enum PortScanner {
    /// Probe hook (tests swap it).
    nonisolated(unsafe) public static var probe: @Sendable (_ host: String, _ port: UInt16, _ timeout: TimeInterval, _ banner: Bool) async -> (TCPProbeResult, String?) = { h, p, t, b in
        await TCPProbe.connect(host: h, port: p, timeout: t, banner: b)
    }

    /// Scans with at most `concurrency` connections at a time (iOS caps open sockets per app).
    public static func scan(host: String, ports: [UInt16], options: PortScanOptions,
                            onResult: @escaping @Sendable (PortResult, Int) -> Void) async -> [PortResult] {
        let limit = max(1, min(options.concurrency, 200))
        var results: [PortResult] = []
        results.reserveCapacity(ports.count)
        await withTaskGroup(of: PortResult.self) { group in
            var iterator = ports.makeIterator()
            var running = 0
            func addNext() -> Bool {
                guard let p = iterator.next() else { return false }
                group.addTask {
                    let (r, banner) = await probe(host, p, options.timeout, options.grabBanners)
                    switch r {
                    case .open(let ms): return PortResult(port: p, state: .open, ms: ms, banner: banner)
                    case .refused(let ms): return PortResult(port: p, state: .closed, ms: ms)
                    case .timeout, .failed: return PortResult(port: p, state: .filtered, ms: nil)
                    }
                }
                return true
            }
            while running < limit, addNext() { running += 1 }
            var done = 0
            while let r = await group.next() {
                done += 1
                results.append(r)
                onResult(r, done)
                if Task.isCancelled { group.cancelAll(); continue }
                if !addNext() { running -= 1 }
            }
        }
        return results.sorted { $0.port < $1.port }
    }

    public static func csv(_ results: [PortResult], host: String) -> String {
        var lines = ["host,port,state,service,ms,banner"]
        for r in results {
            lines.append(NetFormat.csvLine([host, String(r.port), r.state.rawValue, r.service ?? "", r.ms.map { String(format: "%.1f", $0) } ?? "", r.banner ?? ""]))
        }
        return lines.joined(separator: "\n")
    }

    public static func json(_ results: [PortResult], host: String) -> String {
        struct Out: Encodable { let host: String; let date: Date; let ports: [PortResult] }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return (try? String(decoding: enc.encode(Out(host: host, date: Date(), ports: results)), as: UTF8.self)) ?? "{}"
    }
}
