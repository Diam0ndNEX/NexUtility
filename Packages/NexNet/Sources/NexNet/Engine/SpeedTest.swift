import Foundation
import NexCore

public enum SpeedProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case cloudflare, mlab
    public var id: String { rawValue }
    public var title: String { switch self { case .cloudflare: "Cloudflare"; case .mlab: "M-Lab (NDT7)" } }
}

public struct SpeedTestOptions: Codable, Sendable, Equatable {
    public enum Length: String, CaseIterable, Codable, Sendable, Identifiable {
        case quick, full
        public var id: String { rawValue }
        public var title: String { switch self { case .quick: "Quick (≈15 s)"; case .full: "Full (≈35 s)" } }
        public var transferSeconds: Double { self == .quick ? 6 : 14 }
        public var latencySamples: Int { self == .quick ? 10 : 20 }
    }
    public var provider: SpeedProvider = .cloudflare
    public var length: Length = .quick
    public var streams = 6
    public var download = true
    public var upload = true
    /// Tests shorten the transfer phases with this.
    public var transferSecondsOverride: Double?
    public init() {}
}

public enum SpeedPhase: String, Sendable, Codable { case connecting, latency, download, upload, done
    public var title: String {
        switch self {
        case .connecting: "Connecting"
        case .latency: "Latency"
        case .download: "Download"
        case .upload: "Upload"
        case .done: "Done"
        }
    }
}

public enum SpeedEvent: Sendable {
    case phase(SpeedPhase)
    case server(String)
    /// Live throughput (bits per second) during download or upload.
    case throughput(SpeedPhase, Double, progress: Double)
    case latency(Double)
    case loadedLatency(SpeedPhase, Double)
}

/// The finished measurement (also what history stores).
public struct SpeedTestResult: Codable, Sendable, Equatable {
    public var date = Date()
    public var provider: SpeedProvider = .cloudflare
    public var server = ""
    public var downloadBps: Double?
    public var uploadBps: Double?
    public var latency: LatencyStats?
    public var loadedLatencyDown: Double?
    public var loadedLatencyUp: Double?
    public var packetLoss: Double?
    public var downloadBytes: Int64 = 0
    public var uploadBytes: Int64 = 0
    public var networkType = ""
    public var networkName: String?
    public var publicIP: String?

    public var idleLatency: Double? { latency?.median }
    public var jitter: Double? { latency?.jitter }
    /// Extra delay under load ("bufferbloat"), worst of down and up.
    public var bufferbloat: Double? {
        guard let idle = idleLatency else { return nil }
        let loaded = [loadedLatencyDown, loadedLatencyUp].compactMap { $0 }.max()
        return loaded.map { max(0, $0 - idle) }
    }
    /// A/B/C/D/F grade for latency under load, like the Waveform/DSLReports bufferbloat grade.
    public var bufferbloatGrade: String? {
        guard let b = bufferbloat else { return nil }
        switch b { case ..<5: return "A+"; case ..<30: return "A"; case ..<60: return "B"; case ..<200: return "C"; case ..<400: return "D"; default: return "F" }
    }
}

/// Counts bytes over time and turns them into a speed, ignoring the TCP slow-start warm-up.
public final class ThroughputMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [(t: Double, total: Int64)] = []
    private var total: Int64 = 0
    private let start: Double
    private let clock: @Sendable () -> Double

    public init(clock: @escaping @Sendable () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }) {
        self.clock = clock
        start = clock()
        samples = [(0, 0)]
    }

    public func add(_ bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        total += bytes
        let t = clock() - start
        if let last = samples.last, t - last.t < 0.05 { samples[samples.count - 1] = (last.t, total) } else { samples.append((t, total)) }
    }

    public var bytes: Int64 { lock.lock(); defer { lock.unlock() }; return total }
    public var elapsed: Double { clock() - start }

    /// Speed over the last `window` seconds (live gauge).
    public func current(window: Double = 1) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard let last = samples.last else { return 0 }
        let now = max(last.t, clock() - start)
        let from = samples.last { $0.t <= now - window } ?? samples[0]
        let dt = now - from.t
        return dt > 0.1 ? Double(last.total - from.total) * 8 / dt : 0
    }

    /// Final speed: bytes after the warm-up divided by the time, in bits per second.
    public func result(warmup: Double = 1) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let last = samples.last, last.t > 0 else { return nil }
        let w = min(warmup, last.t / 3)
        let base = samples.last { $0.t <= w } ?? samples[0]
        let dt = last.t - base.t
        guard dt > 0.2 else { return last.t > 0 ? Double(last.total) * 8 / last.t : nil }
        return Double(last.total - base.total) * 8 / dt
    }

    /// Seeds samples directly (tests).
    public func seed(_ points: [(Double, Int64)]) {
        lock.lock(); samples = points.map { ($0.0, $0.1) }; total = points.last?.1 ?? 0; lock.unlock()
    }
}

/// What a speed test server must provide. Cloudflare and M-Lab implement it; tests use a mock.
public protocol SpeedBackend: Sendable {
    /// Connects and returns a server description (location).
    func prepare() async throws -> String
    /// One idle latency sample in ms (nil = lost).
    func latencySample() async -> Double?
    /// Downloads until cancelled, reporting received bytes.
    func download(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws
    /// Uploads until cancelled, reporting sent bytes.
    func upload(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws
    func close()
}

public enum SpeedTestEngine {
    nonisolated(unsafe) public static var backendFactory: @Sendable (SpeedProvider) -> any SpeedBackend = { p in
        switch p {
        case .cloudflare: CloudflareSpeedBackend()
        case .mlab: MLabSpeedBackend()
        }
    }
    /// ICMP loss probe; tests replace it.
    nonisolated(unsafe) public static var lossProbe: @Sendable () async -> Double? = {
        guard let ip = IPAddress("1.1.1.1"), let pinger = try? ICMPPinger(target: ip, host: "1.1.1.1", options: { var o = PingOptions(); o.timeout = 1; return o }()) else { return nil }
        var o = PingOptions(); o.count = 20; o.interval = 0.2; o.timeout = 1
        let box = ReplyBox()
        await PingEngine.run(probe: pinger, options: o) { box.add($0) }
        let replies = box.all
        guard !replies.isEmpty, !replies.allSatisfy({ $0.ms == nil && $0.note?.contains("Couldn't") == true }) else { return nil }
        return LatencyStats(samples: replies.map(\.ms)).loss
    }

    /// Network path (tests replace it).
    nonisolated(unsafe) public static var pathProvider: @Sendable () async -> PathSnapshot = { await PathSnapshot.current() }

    public static func run(options: SpeedTestOptions, onEvent: @escaping @Sendable (SpeedEvent) -> Void) async throws -> SpeedTestResult {
        let backend = backendFactory(options.provider)
        defer { backend.close() }
        var result = SpeedTestResult()
        result.provider = options.provider
        let path = await pathProvider()
        guard path.satisfied else { throw NetError("You're offline.") }
        result.networkType = path.summary

        onEvent(.phase(.connecting))
        result.server = try await backend.prepare()
        onEvent(.server(result.server))

        // Idle latency (and packet loss in parallel).
        onEvent(.phase(.latency))
        let lossTask = Task { await lossProbe() }
        var samples: [Double?] = []
        for _ in 0..<(options.transferSecondsOverride == nil ? options.length.latencySamples : 3) {
            try Task.checkCancellation()
            let s = await backend.latencySample()
            samples.append(s)
            if let s { onEvent(.latency(s)) }
        }
        result.latency = LatencyStats(samples: samples)
        result.packetLoss = await lossTask.value

        let seconds = options.transferSecondsOverride ?? options.length.transferSeconds
        if options.download {
            try Task.checkCancellation()
            onEvent(.phase(.download))
            let (bps, bytes, loaded) = try await transfer(phase: .download, seconds: seconds, backend: backend, streams: options.streams, onEvent: onEvent)
            result.downloadBps = bps; result.downloadBytes = bytes; result.loadedLatencyDown = loaded
        }
        if options.upload {
            try Task.checkCancellation()
            onEvent(.phase(.upload))
            let (bps, bytes, loaded) = try await transfer(phase: .upload, seconds: seconds, backend: backend, streams: options.streams, onEvent: onEvent)
            result.uploadBps = bps; result.uploadBytes = bytes; result.loadedLatencyUp = loaded
        }
        result.date = Date()
        onEvent(.phase(.done))
        return result
    }

    /// Runs one direction for `seconds` while sampling latency under load.
    static func transfer(phase: SpeedPhase, seconds: Double, backend: any SpeedBackend, streams: Int,
                         onEvent: @escaping @Sendable (SpeedEvent) -> Void) async throws -> (Double?, Int64, Double?) {
        let meter = ThroughputMeter()
        let loaded = ReplyBox()
        let ended = OnceFlag()
        let work = Task {
            defer { _ = ended.set() }
            if phase == .download { try await backend.download(streams: streams, onBytes: { meter.add($0) }) }
            else { try await backend.upload(streams: streams, onBytes: { meter.add($0) }) }
        }
        let probes = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            var i = 0
            while !Task.isCancelled {
                if let ms = await backend.latencySample() {
                    loaded.add(PingReply(sequence: i, ms: ms))
                    onEvent(.loadedLatency(phase, ms))
                }
                i += 1
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        let start = Date()
        var failure: Error?
        while Date().timeIntervalSince(start) < seconds {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
            onEvent(.throughput(phase, meter.current(), progress: min(1, Date().timeIntervalSince(start) / seconds)))
            // A backend that ended early (error or finished) stops the phase.
            if ended.isSet { break }
        }
        work.cancel(); probes.cancel()
        if case .failure(let e) = await work.result, !(e is CancellationError), meter.bytes == 0 { failure = e }
        if Task.isCancelled { throw CancellationError() }
        if let failure { throw failure }
        let loadedMedian = LatencyStats(samples: loaded.all.map(\.ms)).median
        return (meter.result(), meter.bytes, loadedMedian)
    }
}

final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [PingReply] = []
    func add(_ r: PingReply) { lock.lock(); v.append(r); lock.unlock() }
    var all: [PingReply] { lock.lock(); defer { lock.unlock() }; return v }
}

// MARK: Cloudflare (speed.cloudflare.com)

final class CloudflareSpeedBackend: NSObject, SpeedBackend, URLSessionDataDelegate, @unchecked Sendable {
    static let base = "https://speed.cloudflare.com"
    private let lock = NSLock()
    private var counters: [Int: @Sendable (Int64) -> Void] = [:]
    private var transferSession: URLSession!

    override init() {
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 8
        transferSession = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }
    private let latencySession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.timeoutIntervalForRequest = 5
        return URLSession(configuration: c)
    }()

    func prepare() async throws -> String {
        let (data, resp) = try await latencySession.data(from: URL(string: "\(Self.base)/cdn-cgi/trace")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NetError("Cloudflare's speed test server isn't answering.") }
        let trace = CloudflareTrace.parse(String(decoding: data, as: UTF8.self))
        let colo = trace["colo"].map { CloudflareTrace.cityName(colo: $0) } ?? "Cloudflare"
        return "Cloudflare \(colo)"
    }

    func latencySample() async -> Double? {
        var req = URLRequest(url: URL(string: "\(Self.base)/__down?bytes=0&r=\(UInt32.random(in: 0...UInt32.max))")!)
        req.setValue(NetHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        let m = MetricsCollector()
        guard let (_, resp) = try? await latencySession.data(for: req, delegate: m), let http = resp as? HTTPURLResponse, let ttfb = m.ttfb else { return nil }
        // Subtract the server's own processing time (Server-Timing: cfRequestDuration;dur=1.23).
        let serverMs = http.value(forHTTPHeaderField: "Server-Timing").flatMap(CloudflareTrace.serverDuration) ?? 0
        return max(0.1, ttfb - serverMs)
    }

    func download(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, streams) {
                group.addTask {
                    var size = 10_000_000
                    while !Task.isCancelled {
                        let url = URL(string: "\(Self.base)/__down?bytes=\(size)")!
                        try await self.run(self.transferSession.dataTask(with: url), onBytes: onBytes)
                        size = min(size * 2, 100_000_000)
                    }
                }
            }
            try await group.next()
            group.cancelAll()
        }
    }

    func upload(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        let body = Data(count: 8_000_000)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, streams) {
                group.addTask {
                    while !Task.isCancelled {
                        var req = URLRequest(url: URL(string: "\(Self.base)/__up")!)
                        req.httpMethod = "POST"
                        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                        try await self.run(self.transferSession.uploadTask(with: req, from: body), onBytes: onBytes)
                    }
                }
            }
            try await group.next()
            group.cancelAll()
        }
    }

    private var finishers: [Int: CheckedContinuation<Void, Error>] = [:]

    private func run(_ task: URLSessionTask, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                counters[task.taskIdentifier] = onBytes
                finishers[task.taskIdentifier] = cont
                lock.unlock()
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask.originalRequest?.httpMethod != "POST" else { return }
        lock.lock(); let c = counters[dataTask.taskIdentifier]; lock.unlock()
        c?(Int64(data.count))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); let c = counters[task.taskIdentifier]; lock.unlock()
        c?(bytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        counters[task.taskIdentifier] = nil
        let f = finishers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        if let error { f?.resume(throwing: (error as NSError).code == NSURLErrorCancelled ? CancellationError() : error) } else { f?.resume() }
    }

    func close() {
        transferSession.invalidateAndCancel()
        latencySession.invalidateAndCancel()
    }
}

/// Cloudflare's /cdn-cgi/trace key=value format and server timing.
public enum CloudflareTrace {
    public static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let kv = line.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
    }

    /// "cfRequestDuration;dur=12.3" → 12.3.
    public static func serverDuration(_ header: String) -> Double? {
        for part in header.split(separator: ",") {
            for item in part.split(separator: ";") where item.trimmingCharacters(in: .whitespaces).hasPrefix("dur=") {
                return Double(item.trimmingCharacters(in: .whitespaces).dropFirst(4))
            }
        }
        return nil
    }

    /// IATA code → city for the most common Cloudflare locations (falls back to the code).
    public static func cityName(colo: String) -> String {
        let map = ["VIE": "Vienna", "FRA": "Frankfurt", "MUC": "Munich", "ZRH": "Zurich", "PRG": "Prague", "BUD": "Budapest", "AMS": "Amsterdam",
                   "LHR": "London", "CDG": "Paris", "MXP": "Milan", "MAD": "Madrid", "WAW": "Warsaw", "ARN": "Stockholm", "CPH": "Copenhagen",
                   "BER": "Berlin", "HAM": "Hamburg", "DUS": "Düsseldorf", "BRU": "Brussels", "DUB": "Dublin", "OSL": "Oslo", "HEL": "Helsinki",
                   "IST": "Istanbul", "ZAG": "Zagreb", "LJU": "Ljubljana", "BTS": "Bratislava", "SOF": "Sofia", "OTP": "Bucharest", "ATH": "Athens",
                   "JFK": "New York", "EWR": "Newark", "IAD": "Ashburn", "ORD": "Chicago", "DFW": "Dallas", "LAX": "Los Angeles", "SJC": "San Jose",
                   "SEA": "Seattle", "MIA": "Miami", "ATL": "Atlanta", "YYZ": "Toronto", "NRT": "Tokyo", "SIN": "Singapore", "HKG": "Hong Kong",
                   "SYD": "Sydney", "GRU": "São Paulo", "DXB": "Dubai", "BOM": "Mumbai", "JNB": "Johannesburg"]
        return map[colo.uppercased()].map { "\($0) (\(colo))" } ?? colo
    }
}

// MARK: M-Lab NDT7 (WebSocket)

final class MLabSpeedBackend: NSObject, SpeedBackend, @unchecked Sendable {
    private var downloadURL: URL?
    private var uploadURL: URL?
    private var host: String?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    func prepare() async throws -> String {
        let (data, resp) = try await session.data(from: URL(string: "https://locate.measurementlab.net/v2/nearest/ndt/ndt7")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw NetError("M-Lab's server locator isn't answering. Try Cloudflare.") }
        guard let (down, up, machine, place) = Self.parseLocate(data) else { throw NetError("M-Lab didn't offer a server right now. Try Cloudflare.") }
        downloadURL = down; uploadURL = up; host = machine
        return "M-Lab \(place)"
    }

    static func parseLocate(_ data: Data) -> (URL, URL, String, String)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]], let first = results.first,
              let urls = first["urls"] as? [String: String],
              let d = urls["wss:///ndt/v7/download"].flatMap(URL.init(string:)),
              let u = urls["wss:///ndt/v7/upload"].flatMap(URL.init(string:)) else { return nil }
        let machine = first["machine"] as? String ?? d.host ?? "server"
        let loc = first["location"] as? [String: Any]
        let place = [loc?["city"] as? String, loc?["country"] as? String].compactMap { $0 }.joined(separator: ", ")
        return (d, u, machine, place.isEmpty ? machine : place)
    }

    func latencySample() async -> Double? {
        guard let host = downloadURL?.host else { return nil }
        let (r, _) = await TCPProbe.connect(host: host, port: 443, timeout: 2)
        return r.ms
    }

    func download(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        guard let url = downloadURL else { throw NetError("No M-Lab server.") }
        let ws = session.webSocketTask(with: url, protocols: ["net.measurementlab.ndt.v7"])
        ws.maximumMessageSize = 1 << 24
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let msg = try await ws.receive()
                switch msg {
                case .data(let d): onBytes(Int64(d.count))
                case .string(let s): onBytes(Int64(s.utf8.count))
                @unknown default: break
                }
            }
        } onCancel: { ws.cancel(with: .normalClosure, reason: nil) }
    }

    func upload(streams: Int, onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        guard let url = uploadURL else { throw NetError("No M-Lab server.") }
        let ws = session.webSocketTask(with: url, protocols: ["net.measurementlab.ndt.v7"])
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        var size = 1 << 13
        var sent: Int64 = 0
        let start = Date()
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let chunk = Data(count: size)
                try await ws.send(.data(chunk))
                sent += Int64(size)
                onBytes(Int64(size))
                // NDT7 spec: grow messages while they are below 1/16 of the bytes sent so far (max 16 MiB).
                if size < (1 << 24), Int64(size) < sent / 16 { size *= 2 }
                if Date().timeIntervalSince(start) > 60 { break }
            }
        } onCancel: { ws.cancel(with: .normalClosure, reason: nil) }
    }

    func close() { session.invalidateAndCancel() }
}

// MARK: History, reliability and readiness

/// A saved speed test (synced like other records).
public struct SpeedTestRecord: SyncRecord, Hashable {
    public var id: String
    public var modifiedAt: Date
    public var isDeleted: Bool
    public var result: SpeedTestResult

    public init(result: SpeedTestResult) {
        id = UUID().uuidString; modifiedAt = result.date; isDeleted = false; self.result = result
    }
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.modifiedAt == b.modifiedAt }
    public func hash(into h: inout Hasher) { h.combine(id); h.combine(modifiedAt) }
}

public enum SpeedHistory {
    /// Consistency of repeated runs (0–100): 100 minus the coefficient of variation of download speed, in %.
    public static func reliability(_ results: [SpeedTestResult]) -> Double? {
        let d = results.compactMap(\.downloadBps)
        guard d.count >= 3 else { return nil }
        let mean = d.reduce(0, +) / Double(d.count)
        guard mean > 0 else { return 0 }
        let sd = (d.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(d.count)).squareRoot()
        return max(0, min(100, 100 - sd / mean * 100))
    }

    public static func csv(_ results: [SpeedTestResult]) -> String {
        var lines = ["date,provider,server,network,network_name,download_mbps,upload_mbps,latency_ms,jitter_ms,loaded_latency_down_ms,loaded_latency_up_ms,packet_loss_pct"]
        for r in results.sorted(by: { $0.date < $1.date }) {
            lines.append(NetFormat.csvLine([
                NetFormat.iso.string(from: r.date), r.provider.title, r.server, r.networkType, r.networkName ?? "",
                r.downloadBps.map { String(format: "%.2f", $0 / 1e6) } ?? "", r.uploadBps.map { String(format: "%.2f", $0 / 1e6) } ?? "",
                r.idleLatency.map { String(format: "%.1f", $0) } ?? "", r.jitter.map { String(format: "%.1f", $0) } ?? "",
                r.loadedLatencyDown.map { String(format: "%.1f", $0) } ?? "", r.loadedLatencyUp.map { String(format: "%.1f", $0) } ?? "",
                r.packetLoss.map { String(format: "%.1f", $0 * 100) } ?? "",
            ]))
        }
        return lines.joined(separator: "\n")
    }
}

/// Pass / borderline / fail verdicts for common uses, from measured values.
public struct Readiness: Sendable, Identifiable, Equatable {
    public enum Verdict: String, Sendable { case pass = "Good", borderline = "Borderline", fail = "Poor", unknown = "Not measured" }
    public var id: String { use }
    public let use: String
    public let symbol: String
    public let verdict: Verdict
    public let reason: String

    public struct Input: Sendable {
        public var downloadBps: Double?
        public var uploadBps: Double?
        public var latency: Double?
        public var jitter: Double?
        public var loss: Double?
        public var loadedLatency: Double?
        public init(downloadBps: Double? = nil, uploadBps: Double? = nil, latency: Double? = nil, jitter: Double? = nil, loss: Double? = nil, loadedLatency: Double? = nil) {
            self.downloadBps = downloadBps; self.uploadBps = uploadBps; self.latency = latency; self.jitter = jitter; self.loss = loss; self.loadedLatency = loadedLatency
        }
        public init(_ r: SpeedTestResult) {
            self.init(downloadBps: r.downloadBps, uploadBps: r.uploadBps, latency: r.idleLatency, jitter: r.jitter, loss: r.packetLoss,
                      loadedLatency: [r.loadedLatencyDown, r.loadedLatencyUp].compactMap { $0 }.max())
        }
    }

    /// Thresholds (documented in the tool): worst failing check decides.
    public static func evaluate(_ i: Input) -> [Readiness] {
        func mbps(_ b: Double?) -> Double? { b.map { $0 / 1e6 } }
        func grade(_ checks: [(Bool?, Bool?, String)]) -> (Verdict, String) {
            // (passes, failsHard, label)
            var worst = Verdict.pass
            var reasons: [String] = []
            var known = false
            for (ok, bad, label) in checks {
                guard let ok, let bad else { continue }
                known = true
                if bad { worst = .fail; reasons.append(label) }
                else if !ok { if worst != .fail { worst = .borderline }; reasons.append(label) }
            }
            if !known { return (.unknown, "Run a speed test first.") }
            return (worst, reasons.isEmpty ? "Everything is within range." : reasons.joined(separator: ", "))
        }
        let d = mbps(i.downloadBps), u = mbps(i.uploadBps)
        let lat = i.latency, jit = i.jitter, loss = i.loss.map { $0 * 100 }, loaded = i.loadedLatency

        let gaming = grade([
            (lat.map { $0 <= 50 }, lat.map { $0 > 100 }, "latency \(NetFormat.ms(lat))"),
            (jit.map { $0 <= 15 }, jit.map { $0 > 30 }, "jitter \(NetFormat.ms(jit))"),
            (loss.map { $0 < 0.5 }, loss.map { $0 >= 2 }, "packet loss \(String(format: "%.1f %%", loss ?? 0))"),
            (loaded.map { $0 <= 100 }, loaded.map { $0 > 250 }, "lag under load \(NetFormat.ms(loaded))"),
            (d.map { $0 >= 15 }, d.map { $0 < 3 }, "download \(NetFormat.speed(i.downloadBps))"),
        ])
        let calls = grade([
            (u.map { $0 >= 3 }, u.map { $0 < 1 }, "upload \(NetFormat.speed(i.uploadBps))"),
            (d.map { $0 >= 5 }, d.map { $0 < 1.5 }, "download \(NetFormat.speed(i.downloadBps))"),
            (lat.map { $0 <= 100 }, lat.map { $0 > 200 }, "latency \(NetFormat.ms(lat))"),
            (jit.map { $0 <= 30 }, jit.map { $0 > 50 }, "jitter \(NetFormat.ms(jit))"),
            (loss.map { $0 < 1 }, loss.map { $0 >= 3 }, "packet loss"),
            (loaded.map { $0 <= 150 }, loaded.map { $0 > 400 }, "lag under load \(NetFormat.ms(loaded))"),
        ])
        let hd = grade([
            (d.map { $0 >= 10 }, d.map { $0 < 5 }, "download \(NetFormat.speed(i.downloadBps))"),
            (loss.map { $0 < 2 }, loss.map { $0 >= 5 }, "packet loss"),
        ])
        let uhd = grade([
            (d.map { $0 >= 35 }, d.map { $0 < 20 }, "download \(NetFormat.speed(i.downloadBps))"),
            (loss.map { $0 < 1 }, loss.map { $0 >= 3 }, "packet loss"),
        ])
        let browsing = grade([
            (d.map { $0 >= 10 }, d.map { $0 < 2 }, "download \(NetFormat.speed(i.downloadBps))"),
            (lat.map { $0 <= 80 }, lat.map { $0 > 250 }, "latency \(NetFormat.ms(lat))"),
        ])
        return [
            Readiness(use: "Online gaming", symbol: "gamecontroller", verdict: gaming.0, reason: gaming.1),
            Readiness(use: "Video calls", symbol: "video", verdict: calls.0, reason: calls.1),
            Readiness(use: "HD streaming", symbol: "play.rectangle", verdict: hd.0, reason: hd.1),
            Readiness(use: "4K streaming", symbol: "tv", verdict: uhd.0, reason: uhd.1),
            Readiness(use: "Browsing", symbol: "safari", verdict: browsing.0, reason: browsing.1),
        ]
    }
}
