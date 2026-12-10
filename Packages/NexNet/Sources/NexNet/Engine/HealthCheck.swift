import Foundation

/// A plain report every network tool can export (text, CSV-like rows, PDF in the UI layer).
public struct NetReport: Sendable {
    public struct Section: Sendable, Identifiable {
        public var id: String { title }
        public var title: String
        public var rows: [(String, String)]
        public init(_ title: String, _ rows: [(String, String)]) { self.title = title; self.rows = rows }
    }
    public var title: String
    public var date = Date()
    public var sections: [Section]
    public init(title: String, sections: [Section]) { self.title = title; self.sections = sections }

    public var text: String {
        var out = ["\(title)", "Created \(NetFormat.timestamp.string(from: date)) with NexUtility", ""]
        for s in sections {
            out.append(s.title.uppercased())
            let width = min(28, (s.rows.map { $0.0.count }.max() ?? 0) + 2)
            for (k, v) in s.rows {
                let pad = String(repeating: " ", count: max(1, width - k.count))
                let lines = v.split(separator: "\n", omittingEmptySubsequences: false)
                out.append("  \(k)\(pad)\(lines.first ?? "")")
                for more in lines.dropFirst() { out.append("  " + String(repeating: " ", count: width) + more) }
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// Writes the text version to a temp file and returns it (for ShareLink / Save to Files).
    public func writeText(name: String? = nil) throws -> URL {
        let safe = (name ?? title).replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

public enum HealthStatus: String, Sendable { case pending, running, pass, warn, fail, info, skipped }

public struct HealthStep: Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var status: HealthStatus = .pending
    public var value: String = ""
    public var detail: String = ""
    public init(id: String, title: String) { self.id = id; self.title = title }
}

public struct HealthCheckOptions: Codable, Sendable, Equatable {
    public enum Mode: String, CaseIterable, Codable, Sendable, Identifiable {
        case quick, full, batch
        public var id: String { rawValue }
        public var title: String { switch self { case .quick: "Quick"; case .full: "Full network"; case .batch: "Batch" } }
        public var detail: String {
            switch self {
            case .quick: "Connection, router, DNS, internet, latency and a short speed test."
            case .full: "Adds IPv6, DNS benchmark, MTU, captive portal, VPN and bufferbloat."
            case .batch: "Checks DNS, reachability and response time of each host or site in a list."
            }
        }
    }
    public var mode: Mode = .quick
    public var batchTargets = "apple.com\ngoogle.com\ncloudflare.com\ngithub.com"
    public init() {}
}

/// Hooks the checks use (tests replace them with canned answers).
public struct HealthEnvironment: Sendable {
    public var path: @Sendable () async -> PathSnapshot = { await PathSnapshot.current() }
    public var gateway: @Sendable () -> IPAddress? = {
        Interfaces.defaultGatewayV4() ?? LANScanner.localSubnet().map { IPAddress(v4: $0.1.network + 1) }
    }
    public var ping: @Sendable (_ host: String, _ count: Int) async -> LatencyStats? = { host, count in
        var o = PingOptions(); o.count = count; o.interval = 0.25; o.timeout = 1.5
        guard let probe = try? await PingEngine.factory(host, o) else { return nil }
        let box = ReplyBox()
        await PingEngine.run(probe: probe, options: o) { box.add($0) }
        let replies = box.all
        // ICMP not available at all: fall back to TCP 443.
        if replies.allSatisfy({ $0.ms == nil }) {
            o.method = .tcp; o.port = 443
            if let tcp = try? await PingEngine.makeRealProbe(host: host, options: o) {
                let b2 = ReplyBox()
                await PingEngine.run(probe: tcp, options: o) { b2.add($0) }
                if b2.all.contains(where: { $0.ms != nil }) { return LatencyStats(samples: b2.all.map(\.ms)) }
            }
        }
        return LatencyStats(samples: replies.map(\.ms))
    }
    public var dns: @Sendable (_ name: String) async -> DNSAnswer = { await DNSClient.query($0, type: .A, server: .system, timeout: 3) }
    public var http: @Sendable (_ url: URL) async -> (status: Int, ms: Double, body: String)? = { url in
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        req.setValue(NetHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let start = Date()
        guard let (d, r) = try? await URLSession.shared.data(for: req), let h = r as? HTTPURLResponse else { return nil }
        return (h.statusCode, Date().timeIntervalSince(start) * 1000, String(decoding: d.prefix(4096), as: UTF8.self))
    }
    public var speed: @Sendable (_ full: Bool) async -> SpeedTestResult? = { full in
        var o = SpeedTestOptions(); o.length = .quick; o.upload = full
        return try? await SpeedTestEngine.run(options: o) { _ in }
    }
    public var ipv6: @Sendable () async -> IPv6Report = { await IPv6Test.run() }
    public var mtu: @Sendable () async -> Int? = { await PathMTU.discover(to: "1.1.1.1") }
    public var dnsBenchmark: @Sendable () async -> [DNSBenchmarkResult] = {
        await DNSBenchmark.run(servers: [.system] + PublicResolver.common.prefix(4).map { .udp($0.ip) }, domains: 6) { _, _ in }
    }
    public init() {}
}

public enum HealthCheck {
    public static func steps(for mode: HealthCheckOptions.Mode, targets: [String] = []) -> [HealthStep] {
        switch mode {
        case .quick:
            return [.init(id: "connection", title: "Connection"), .init(id: "router", title: "Router"), .init(id: "dns", title: "DNS"),
                    .init(id: "internet", title: "Internet"), .init(id: "latency", title: "Latency"), .init(id: "speed", title: "Speed")]
        case .full:
            return steps(for: .quick) + [.init(id: "captive", title: "Captive portal"), .init(id: "vpn", title: "VPN"), .init(id: "ipv6", title: "IPv6"),
                                         .init(id: "mtu", title: "MTU"), .init(id: "dnsbench", title: "Fastest DNS"), .init(id: "bufferbloat", title: "Bufferbloat")]
        case .batch:
            return targets.map { .init(id: "batch:\($0)", title: $0) }
        }
    }

    public static func targets(from text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == " " }).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public static func run(options: HealthCheckOptions, env: HealthEnvironment = HealthEnvironment(),
                           onStep: @escaping @Sendable (HealthStep) -> Void) async -> [HealthStep] {
        let targets = targets(from: options.batchTargets)
        var steps = steps(for: options.mode, targets: targets)
        func set(_ id: String, _ status: HealthStatus, _ value: String = "", _ detail: String = "") {
            guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
            steps[i].status = status; steps[i].value = value; steps[i].detail = detail
            onStep(steps[i])
        }
        func running(_ id: String) { set(id, .running) }

        if options.mode == .batch {
            for t in targets {
                if Task.isCancelled { break }
                let id = "batch:\(t)"
                running(id)
                let r = await checkTarget(t, env: env)
                set(id, r.0, r.1, r.2)
            }
            return steps
        }

        running("connection")
        let path = await env.path()
        if !path.satisfied {
            set("connection", .fail, "Offline", "No Wi-Fi or cellular connection. Turn off Airplane Mode or join a network.")
            for s in steps where s.status == .pending { set(s.id, .skipped, "", "Skipped because you're offline.") }
            return steps
        }
        var conn = path.summary
        if path.isExpensive { conn += " · metered" }
        if path.isConstrained { conn += " · Low Data Mode" }
        set("connection", .pass, conn, "IPv4 \(path.supportsIPv4 ? "yes" : "no"), IPv6 \(path.supportsIPv6 ? "yes" : "no")")

        running("router")
        if path.primary == .cellular {
            set("router", .info, "Cellular", "On cellular there's no local router to test.")
        } else if let gw = env.gateway() {
            if let s = await env.ping(gw.description, 5), s.received > 0 {
                let status: HealthStatus = (s.avg ?? 0) > 30 || s.loss > 0.2 ? .warn : .pass
                set("router", status, NetFormat.ms(s.avg), "\(gw) answered \(s.received) of \(s.sent) pings." + (status == .warn ? " Slow or lossy Wi-Fi: move closer to the router." : ""))
            } else {
                set("router", .warn, "No reply", "\(gw) didn't answer pings. Many routers ignore them, so this alone isn't a problem.")
            }
        } else {
            set("router", .info, "Unknown", "iOS didn't reveal the router's address.")
        }

        running("dns")
        let d = await env.dns("apple.com")
        if d.ok, !d.answers.isEmpty {
            set("dns", d.ms > 300 ? .warn : .pass, NetFormat.ms(d.ms), "Names resolve." + (d.ms > 300 ? " DNS is slow; try another DNS server." : ""))
        } else {
            set("dns", .fail, "Failing", "Names don't resolve: \(d.statusText). Check your DNS settings or VPN.")
        }

        running("internet")
        let probe = await env.http(URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!)
        let probe2 = probe == nil ? await env.http(URL(string: "https://www.apple.com/library/test/success.html")!) : nil
        if let p = probe ?? probe2, (200..<400).contains(p.status) {
            set("internet", .pass, "Reachable", "Web request answered in \(NetFormat.ms(p.ms)).")
        } else {
            set("internet", .fail, "Unreachable", "The network is up but the internet doesn't answer. Restart the router or check for a login page.")
        }

        running("latency")
        if let s = await env.ping("1.1.1.1", 10), s.received > 0 {
            let status: HealthStatus = (s.avg ?? 0) > 100 || s.loss >= 0.05 ? .warn : .pass
            set("latency", status, NetFormat.ms(s.avg), "Jitter \(NetFormat.ms(s.jitter)), loss \(NetFormat.percent(s.loss, digits: 0)).")
        } else {
            set("latency", .fail, "No reply", "1.1.1.1 didn't answer.")
        }

        running("speed")
        let speed = await env.speed(options.mode == .full)
        if let sp = speed, let down = sp.downloadBps {
            let st: HealthStatus = down < 5_000_000 ? .warn : .pass
            var v = "↓ \(NetFormat.speed(down))"
            if let up = sp.uploadBps { v += "  ↑ \(NetFormat.speed(up))" }
            set("speed", st, v, sp.server)
        } else {
            set("speed", .warn, "Failed", "The speed test didn't finish.")
        }
        guard options.mode == .full else { return steps }

        running("captive")
        if let c = await env.http(URL(string: "http://captive.apple.com/hotspot-detect.html")!) {
            if c.body.contains("Success") { set("captive", .pass, "None", "No login page is intercepting traffic.") }
            else { set("captive", .warn, "Detected", "A captive portal (hotel, café or train Wi-Fi) is intercepting web traffic. Open Safari to sign in.") }
        } else { set("captive", .info, "Unknown", "Couldn't run the check.") }

        set("vpn", path.vpnActive ? .info : .pass, path.vpnActive ? "Active" : "None",
            path.vpnActive ? "A VPN or iCloud Private Relay tunnel is active, so results show the VPN's path." : "Traffic goes directly to your provider.")

        running("ipv6")
        let v6 = await env.ipv6()
        set("ipv6", v6.score >= 7 ? .pass : v6.score > 0 ? .warn : .info, "\(v6.score)/10", v6.summary)

        running("mtu")
        if let m = await env.mtu() {
            set("mtu", m >= 1400 ? .pass : .warn, "\(m) bytes", m >= 1500 ? "Full-size packets pass." : m >= 1400 ? "Normal for PPPoE, VPN or cellular." : "Small: large packets get fragmented or lost.")
        } else { set("mtu", .info, "Unknown", "Couldn't measure (ICMP blocked).") }

        running("dnsbench")
        let bench = await env.dnsBenchmark()
        if let best = bench.first, let ms = best.cachedStats.median {
            let system = bench.first { $0.server == .system }
            var detail = "Fastest: \(best.name)."
            if let sys = system, let sm = sys.cachedStats.median, best.server != .system { detail += " Your current DNS: \(NetFormat.ms(sm))." }
            set("dnsbench", .info, "\(best.name) \(NetFormat.ms(ms))", detail)
        } else { set("dnsbench", .warn, "Failed", "No DNS server answered.") }

        if let sp = speed, let grade = sp.bufferbloatGrade {
            set("bufferbloat", ["A+", "A", "B"].contains(grade) ? .pass : .warn, "Grade \(grade)",
                "Latency rises \(NetFormat.ms(sp.bufferbloat)) under load." + (["A+", "A", "B"].contains(grade) ? "" : " Video calls and games may lag while something downloads. A router with SQM/QoS fixes this."))
        } else { set("bufferbloat", .info, "Unknown", "Needs a completed speed test.") }
        return steps
    }

    /// One target of a batch check: DNS, TCP or ICMP reachability, and an HTTP request for names/URLs.
    static func checkTarget(_ target: String, env: HealthEnvironment) async -> (HealthStatus, String, String) {
        let host = HostResolver.cleanHost(target)
        var parts: [String] = []
        if IPAddress(host) == nil {
            let d = await env.dns(host)
            guard d.ok, !d.answers.isEmpty else { return (.fail, "DNS failed", d.statusText) }
            parts.append("DNS \(NetFormat.ms(d.ms))")
        }
        let p = await env.ping(host, 4)
        if let p, p.received > 0 { parts.append("ping \(NetFormat.ms(p.avg)), loss \(NetFormat.percent(p.loss, digits: 0))") }
        if IPAddress(host) == nil || target.contains("://"), let url = WebsiteTester.normalize(target) {
            if let h = await env.http(url) {
                parts.append("HTTP \(h.status) in \(NetFormat.ms(h.ms))")
                let st: HealthStatus = h.status >= 500 ? .fail : h.status >= 400 ? .warn : .pass
                return (st, "HTTP \(h.status)", parts.joined(separator: " · "))
            }
            return (p?.received ?? 0 > 0 ? .warn : .fail, "No web reply", parts.joined(separator: " · "))
        }
        if let p, p.received > 0 { return (p.loss > 0.25 ? .warn : .pass, NetFormat.ms(p.avg), parts.joined(separator: " · ")) }
        return (.fail, "No reply", "Didn't answer ping or TCP.")
    }

    public static func report(_ steps: [HealthStep], mode: HealthCheckOptions.Mode) -> NetReport {
        let rows = steps.map { s in (s.title, ([statusWord(s.status), s.value].filter { !$0.isEmpty }.joined(separator: " · ")) + (s.detail.isEmpty ? "" : "\n" + s.detail)) }
        return NetReport(title: "Network check (\(mode.title))", sections: [.init("Results", rows)])
    }

    public static func statusWord(_ s: HealthStatus) -> String {
        switch s { case .pass: "OK"; case .warn: "Warning"; case .fail: "Problem"; case .info: "Info"; case .skipped: "Skipped"; case .pending: "Not run"; case .running: "Running" }
    }
}

/// Path MTU discovery with "don't fragment" pings (binary search).
public enum PathMTU {
    public static func discover(to host: String) async -> Int? {
        guard let ip = try? await HostResolver.resolveOne(host, prefer: .v4), let sock = try? ICMPSocket(family: .v4) else { return nil }
        defer { sock.close() }
        sock.setDontFragment()
        let id = UInt16.random(in: 1...0xFFFE)
        var seq: UInt16 = 0
        func fits(_ payload: Int) async -> Bool {
            seq &+= 1
            let s = seq
            return await withCheckedContinuation { cont in
                DispatchQueue.global().async {
                    do { try sock.send(ICMPPacket.echoRequest(v6: false, identifier: id, sequence: s, payloadSize: payload), to: ip) } catch { cont.resume(returning: false); return }
                    let end = Date().addingTimeInterval(1.2)
                    while Date() < end {
                        guard let (d, _) = sock.receive(timeout: end.timeIntervalSinceNow), let p = sock.parse(d) else { continue }
                        if p.identifier == id && p.sequence == s { cont.resume(returning: p.kind == .echoReply); return }
                    }
                    cont.resume(returning: false)
                }
            }
        }
        guard await fits(64) else { return nil }
        var lo = 548, hi = 1472 // payload sizes; MTU = payload + 28
        if await fits(hi) { return hi + 28 }
        while hi - lo > 4 {
            let mid = (lo + hi) / 2
            if await fits(mid) { lo = mid } else { hi = mid }
        }
        return lo + 28
    }
}
