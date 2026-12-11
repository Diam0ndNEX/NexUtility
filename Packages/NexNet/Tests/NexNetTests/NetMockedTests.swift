import Testing
import Foundation
@testable import NexNet

// Engines driven by mocks: no real network traffic, deterministic in CI.

private final class Collector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ t: T) { lock.lock(); items.append(t); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite(.serialized) struct DNSClientMockTests {
    @Test func udpQueryParsesReply() async {
        let saved = DNSClient.transport
        defer { DNSClient.transport = saved }
        DNSClient.transport = { q, _, _ in
            let id = UInt16(q[0]) << 8 | UInt16(q[1])
            return (DNSWireTests.sampleReply(id: id), "UDP")
        }
        let a = await DNSClient.query("www.example.com", type: .A, server: .udp("9.9.9.9"))
        #expect(a.ok)
        #expect(a.transport == "UDP")
        #expect(a.answers.count == 4)
        #expect(a.statusText == "4 records")
        #expect(DNSServer.udp("9.9.9.9").label == "Quad9")
    }

    @Test func mismatchedIdAndErrors() async {
        let saved = DNSClient.transport
        defer { DNSClient.transport = saved }
        DNSClient.transport = { q, _, _ in
            let id = (UInt16(q[0]) << 8 | UInt16(q[1])) &+ 1
            return (DNSWireTests.sampleReply(id: id), "UDP")
        }
        let a = await DNSClient.query("example.com", type: .A, server: .udp("1.1.1.1"))
        #expect(!a.ok)
        DNSClient.transport = { _, _, _ in throw NetError.timeout }
        let b = await DNSClient.query("example.com", type: .A, server: .udp("1.1.1.1"))
        #expect(b.error == "Timed out.")
        DNSClient.transport = { _, _, _ in ([1, 2, 3], "UDP") }
        let c = await DNSClient.query("example.com", type: .A, server: .udp("1.1.1.1"))
        #expect(c.error?.hasPrefix("Bad reply") == true)
    }

    @Test func systemResolverHook() async {
        let saved = DNSClient.systemQuery
        defer { DNSClient.systemQuery = saved }
        DNSClient.systemQuery = { name, type, _ in
            [DNSRecord(name: name + ".", typeCode: type, ttl: 60, value: "10.0.0.1", rdata: [10, 0, 0, 1])]
        }
        let a = await DNSClient.query("router.local", type: .A, server: .system)
        #expect(a.ok && a.transport == "System" && a.answers.first?.value == "10.0.0.1")
    }
}

@Suite(.serialized) struct PortScannerMockTests {
    @Test func scanStatesAndOrder() async throws {
        let saved = PortScanner.probe
        defer { PortScanner.probe = saved }
        PortScanner.probe = { _, port, _, _ in
            switch port {
            case 22: return (.open(ms: 1.5), "SSH-2.0-Test")
            case 80: return (.open(ms: 2), nil)
            case 81: return (.refused(ms: 0.5), nil)
            default: return (.timeout, nil)
            }
        }
        var o = PortScanOptions(); o.concurrency = 3
        let ports = try PortList.parse("20-25,80,81")
        let progress = Collector<Int>()
        let results = await PortScanner.scan(host: "test", ports: ports, options: o) { _, done in progress.add(done) }
        #expect(results.map(\.port) == ports.sorted())
        #expect(results.filter { $0.state == .open }.map(\.port) == [22, 80])
        #expect(results.first { $0.port == 81 }?.state == .closed)
        #expect(results.first { $0.port == 22 }?.banner == "SSH-2.0-Test")
        #expect(progress.all.sorted() == Array(1...ports.count))
        let csv = PortScanner.csv(results.filter { $0.state == .open }, host: "test")
        #expect(csv.contains("test,22,Open,SSH,1.5,SSH-2.0-Test"))
    }
}

private struct ScriptedProbe: PingProbe {
    let targetDescription = "mock"
    func probe(sequence: Int) async -> PingReply {
        PingReply(sequence: sequence, ms: sequence == 2 ? nil : Double(10 + sequence), ttl: 57, note: sequence == 2 ? "Timed out" : nil)
    }
    func close() {}
}

@Suite struct PingMockTests {
    @Test func runsCountAndCollectsStats() async {
        var o = PingOptions(); o.count = 5; o.interval = 0.2
        let box = Collector<PingReply>()
        await PingEngine.run(probe: ScriptedProbe(), options: o) { box.add($0) }
        let replies = box.all.sorted { $0.sequence < $1.sequence }
        #expect(replies.map(\.sequence) == [0, 1, 2, 3, 4])
        let s = LatencyStats(samples: replies.map(\.ms))
        #expect(s.lost == 1 && s.min == 10 && s.max == 14)
    }
}

private struct ScriptedRoute: TraceProber {
    let silent: Bool
    func probe(ttl: Int, index: Int) async -> (IPAddress?, Double?, reached: Bool, note: String?) {
        if silent { return (nil, nil, false, nil) }
        switch ttl {
        case 1: return (IPAddress("192.168.1.1"), 1.2, false, nil)
        case 2: return (nil, nil, false, nil)
        default: return (IPAddress("1.1.1.1"), 9.5, true, nil)
        }
    }
    func close() {}
}

@Suite(.serialized) struct TracerouteMockTests {
    @Test func stopsAtTarget() async throws {
        let saved = TracerouteEngine.factory
        defer { TracerouteEngine.factory = saved }
        TracerouteEngine.factory = { _, _ in ScriptedRoute(silent: false) }
        var o = TracerouteOptions(); o.resolveNames = false; o.lookupOwners = false
        let seen = Collector<Int>()
        let hops = try await TracerouteEngine.run(target: IPAddress("1.1.1.1")!, options: o) { seen.add($0.ttl) }
        #expect(hops.count == 3)
        #expect(hops[1].allLost && hops[2].reachedTarget)
        #expect(hops[0].times.count == 3)
        #expect(seen.all == [1, 2, 3])
        let text = TracerouteEngine.text(hops: hops, target: "one.one.one.one")
        #expect(text.contains(" 2  *  *  *  *"))
        #expect(text.contains("192.168.1.1"))
    }

    @Test func givesUpAfterTenSilentHops() async throws {
        let saved = TracerouteEngine.factory
        defer { TracerouteEngine.factory = saved }
        TracerouteEngine.factory = { _, _ in ScriptedRoute(silent: true) }
        var o = TracerouteOptions(); o.resolveNames = false; o.lookupOwners = false; o.probesPerHop = 1
        let hops = try await TracerouteEngine.run(target: IPAddress("1.1.1.1")!, options: o) { _ in }
        #expect(hops.count == 10)
    }
}

private struct MockSpeedBackend: SpeedBackend {
    let failDownload: Bool
    func prepare() async throws -> String { "Mock, Vienna" }
    func latencySample() async -> Double? { 12 }
    func download(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        if failDownload { throw NetError("Server refused") }
        while !Task.isCancelled { onBytes(250_000); try await Task.sleep(nanoseconds: 20_000_000) }
    }
    func upload(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        while !Task.isCancelled { onBytes(50_000); try await Task.sleep(nanoseconds: 20_000_000) }
    }
    func close() {}
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct SpeedEngineMockTests {
    static let online = PathSnapshot(satisfied: true, interfaces: [.wifi], isExpensive: false, isConstrained: false,
                                     supportsIPv4: true, supportsIPv6: true, supportsDNS: true, vpnActive: false)

    func withMocks(fail: Bool = false, path: PathSnapshot = online, _ body: () async throws -> Void) async rethrows {
        let f = SpeedTestEngine.backendFactory, l = SpeedTestEngine.lossProbe, p = SpeedTestEngine.pathProvider
        defer { SpeedTestEngine.backendFactory = f; SpeedTestEngine.lossProbe = l; SpeedTestEngine.pathProvider = p }
        SpeedTestEngine.backendFactory = { _ in MockSpeedBackend(failDownload: fail) }
        SpeedTestEngine.lossProbe = { 0 }
        SpeedTestEngine.pathProvider = { path }
        try await body()
    }

    @Test func fullRunWithMockBackend() async throws {
        try await withMocks {
            var o = SpeedTestOptions(); o.transferSecondsOverride = 1.2
            let events = Collector<String>()
            let r = try await SpeedTestEngine.run(options: o) { e in
                if case .phase(let p) = e { events.add(p.rawValue) }
            }
            #expect(events.all == ["connecting", "latency", "download", "upload", "done"])
            #expect(r.server == "Mock, Vienna")
            #expect(r.latency?.median == 12 && r.packetLoss == 0)
            // 250 kB per 20 ms ≈ 100 Mbit/s; sleeping on a busy CI machine only makes it slower.
            #expect((r.downloadBps ?? 0) > 5e6 && (r.downloadBps ?? 0) < 200e6)
            #expect((r.uploadBps ?? 0) > 0 && (r.uploadBps ?? 0) < (r.downloadBps ?? 0))
            #expect(r.downloadBytes > 0 && r.networkType == "Wi-Fi")
        }
    }

    @Test func offlineAndFailures() async throws {
        await withMocks(path: .offline) {
            await expectThrowsAsync(NetError.self) { _ = try await SpeedTestEngine.run(options: SpeedTestOptions()) { _ in } }
        }
        await withMocks(fail: true) {
            var o = SpeedTestOptions(); o.transferSecondsOverride = 1; o.upload = false
            await expectThrowsAsync(NetError.self) { _ = try await SpeedTestEngine.run(options: o) { _ in } }
        }
    }
}

@Suite struct HealthCheckMockTests {
    static func env(online: Bool = true, dnsOK: Bool = true) -> HealthEnvironment {
        var e = HealthEnvironment()
        e.path = { online ? SpeedEngineMockTests.online : .offline }
        e.gateway = { IPAddress("192.168.1.1") }
        e.ping = { _, n in LatencyStats(samples: Array(repeating: 8.0, count: n)) }
        e.dns = { name in
            DNSAnswer(server: .system, message: nil, records: dnsOK ? [DNSRecord(name: name, typeCode: 1, ttl: 60, value: "1.2.3.4", rdata: [1, 2, 3, 4])] : [],
                      ms: 14, transport: "System", error: dnsOK ? nil : "No such name")
        }
        e.http = { url in (status: url.host == "bad.example" ? 503 : 200, ms: 40.0, body: "<html>Success</html>") }
        e.speed = { _ in
            var r = SpeedTestResult(); r.downloadBps = 120e6; r.uploadBps = 30e6; r.server = "Mock"
            r.latency = LatencyStats(samples: [10, 10, 10]); r.loadedLatencyDown = 70
            return r
        }
        e.ipv6 = {
            IPv6Report(checks: ["IPv6 address", "IPv6 DNS records", "IPv6-only site", "Dual-stack site uses IPv6", "IPv6 DNS server"]
                .map { IPv6Report.Check(title: $0, passed: true, detail: "") })
        }
        e.mtu = { 1500 }
        e.dnsBenchmark = { [] }
        return e
    }

    @Test func quickCheckAllGreen() async {
        let steps = await HealthCheck.run(options: HealthCheckOptions(), env: Self.env()) { _ in }
        #expect(steps.map(\.id) == ["connection", "router", "dns", "internet", "latency", "speed"])
        let allPass = steps.allSatisfy { $0.status == .pass }
        #expect(allPass, "\(steps.map { "\($0.id)=\($0.status)" })")
        let report = HealthCheck.report(steps, mode: .quick).text
        #expect(report.contains("Network check (Quick)") && report.contains("OK · 8.00 ms"))
    }

    @Test func offlineSkipsTheRest() async {
        let steps = await HealthCheck.run(options: HealthCheckOptions(), env: Self.env(online: false)) { _ in }
        #expect(steps.first?.status == .fail)
        let restSkipped = steps.dropFirst().allSatisfy { $0.status == .skipped }
        #expect(restSkipped)
    }

    @Test func fullModeAddsChecks() async {
        var o = HealthCheckOptions(); o.mode = .full
        let steps = await HealthCheck.run(options: o, env: Self.env()) { _ in }
        #expect(steps.count == 12)
        #expect(steps.first { $0.id == "captive" }?.status == .pass)
        #expect(steps.first { $0.id == "mtu" }?.value == "1500 bytes")
        #expect(steps.first { $0.id == "bufferbloat" }?.status == .warn) // 60 ms extra = grade C
        #expect(steps.first { $0.id == "dnsbench" }?.status == .warn)
        let unfinished = steps.contains { $0.status == .pending || $0.status == .running }
        #expect(!unfinished)
    }

    @Test func batchTargets() async {
        var o = HealthCheckOptions(); o.mode = .batch; o.batchTargets = "apple.com, bad.example\n10.0.0.1 apple.com"
        #expect(HealthCheck.targets(from: o.batchTargets) == ["apple.com", "bad.example", "10.0.0.1"])
        let steps = await HealthCheck.run(options: o, env: Self.env()) { _ in }
        #expect(steps.map(\.status) == [.pass, .fail, .pass])
        let failing = await HealthCheck.run(options: o, env: Self.env(dnsOK: false)) { _ in }
        #expect(failing[0].value == "DNS failed" && failing[2].status == .pass)
    }
}
