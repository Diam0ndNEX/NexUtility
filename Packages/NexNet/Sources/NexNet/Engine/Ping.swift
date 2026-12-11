import Foundation
import Darwin

public enum PingMethod: String, CaseIterable, Codable, Sendable, Identifiable {
    case icmp, tcp, http
    public var id: String { rawValue }
    public var title: String { switch self { case .icmp: "ICMP"; case .tcp: "TCP"; case .http: "HTTP" } }
    public var detail: String {
        switch self {
        case .icmp: "Classic ping (echo request)"
        case .tcp: "Time to open a TCP connection, works where ICMP is blocked"
        case .http: "Time to first byte of a web request"
        }
    }
}

public struct PingOptions: Codable, Sendable, Equatable {
    public var hosts: [String] = ["1.1.1.1"]
    public var method: PingMethod = .icmp
    /// 0 = until stopped.
    public var count: Int = 10
    public var interval: Double = 1
    public var payloadSize: Int = 56
    public var timeout: Double = 2
    public var ttl: Int = 64
    public var port: Int = 443
    public var prefer: HostResolver.Preference = .any
    public var useHTTPS: Bool = true
    public init() {}
}

public struct PingReply: Sendable, Identifiable, Equatable {
    public var id: Int { sequence }
    public let sequence: Int
    public let date: Date
    /// Round-trip time in ms; nil = lost.
    public let ms: Double?
    public let ttl: Int?
    public let note: String?
    public init(sequence: Int, date: Date = Date(), ms: Double?, ttl: Int? = nil, note: String? = nil) {
        self.sequence = sequence; self.date = date; self.ms = ms; self.ttl = ttl; self.note = note
    }
}

/// Sends one probe and reports the reply. Real probes use sockets; tests pass a mock.
public protocol PingProbe: Sendable {
    var targetDescription: String { get }
    func probe(sequence: Int) async -> PingReply
    func close()
}

/// Creates probes for a host. Swap `PingEngine.factory` in tests.
public enum PingEngine {
    public typealias Factory = @Sendable (_ host: String, _ options: PingOptions) async throws -> any PingProbe
    nonisolated(unsafe) public static var factory: Factory = { host, options in try await makeRealProbe(host: host, options: options) }

    public static func makeRealProbe(host: String, options: PingOptions) async throws -> any PingProbe {
        switch options.method {
        case .icmp:
            let ip = try await HostResolver.resolveOne(host, prefer: options.prefer)
            return try ICMPPinger(target: ip, host: host, options: options)
        case .tcp:
            let ip = try await HostResolver.resolveOne(host, prefer: options.prefer)
            return TCPPinger(target: ip, host: host, port: UInt16(clamping: options.port), timeout: options.timeout)
        case .http:
            return try HTTPPinger(host: host, https: options.useHTTPS, timeout: options.timeout)
        }
    }

    /// Runs `count` probes (or until cancelled when count is 0), one every `interval`, overlapping when a reply is slow.
    public static func run(probe: any PingProbe, options: PingOptions, onReply: @escaping @Sendable (PingReply) -> Void) async {
        let interval = max(0.2, options.interval)
        await withTaskGroup(of: Void.self) { group in
            var seq = 0
            while !Task.isCancelled, options.count == 0 || seq < options.count {
                let s = seq
                group.addTask { onReply(await probe.probe(sequence: s)) }
                seq += 1
                if options.count != 0 && seq >= options.count { break }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
            await group.waitForAll()
        }
        probe.close()
    }
}

/// ICMP echo with an unprivileged datagram socket. A reader thread matches replies to waiting probes.
final class ICMPPinger: PingProbe, @unchecked Sendable {
    let target: IPAddress
    let targetDescription: String
    private let socket: ICMPSocket
    private let identifier = UInt16.random(in: 1...0xFFFE)
    private let options: PingOptions
    private let lock = NSLock()
    private var waiting: [UInt16: (sent: UInt64, cont: CheckedContinuation<PingReply, Never>, seq: Int)] = [:]
    private var running = true

    init(target: IPAddress, host: String, options: PingOptions) throws {
        self.target = target
        self.options = options
        self.socket = try ICMPSocket(family: target.family)
        let cleaned = HostResolver.cleanHost(host)
        targetDescription = cleaned == target.description ? cleaned : "\(cleaned) (\(target))"
        socket.setTTL(options.ttl)
        let t = Thread { [weak self] in self?.readLoop() }
        t.name = "nexnet.icmp"
        t.qualityOfService = .userInitiated
        t.start()
    }

    private func readLoop() {
        while true {
            lock.lock(); let go = running; lock.unlock()
            guard go else { return }
            guard let (data, from) = socket.receive(timeout: 0.25) else { continue }
            let now = DispatchTime.now().uptimeNanoseconds
            guard let parsed = socket.parse(data), parsed.identifier == identifier else { continue }
            lock.lock()
            let entry = waiting.removeValue(forKey: parsed.sequence)
            lock.unlock()
            guard let entry else { continue }
            let ms = Double(now - entry.sent) / 1_000_000
            switch parsed.kind {
            case .echoReply:
                entry.cont.resume(returning: PingReply(sequence: entry.seq, ms: ms, ttl: parsed.ttl.map(Int.init)))
            case .timeExceeded:
                entry.cont.resume(returning: PingReply(sequence: entry.seq, ms: nil, note: "TTL expired at \(from?.description ?? "a router")"))
            case .unreachable(let code):
                entry.cont.resume(returning: PingReply(sequence: entry.seq, ms: nil, note: ICMPPacket.unreachableText(code: code, v6: target.family == .v6)))
            case .other:
                lock.lock(); waiting[parsed.sequence] = entry; lock.unlock()
            }
        }
    }

    func probe(sequence: Int) async -> PingReply {
        let seq = UInt16(truncatingIfNeeded: sequence)
        let packet = ICMPPacket.echoRequest(v6: target.family == .v6, identifier: identifier, sequence: seq, payloadSize: options.payloadSize)
        return await withCheckedContinuation { cont in
            lock.lock()
            waiting[seq] = (DispatchTime.now().uptimeNanoseconds, cont, sequence)
            lock.unlock()
            do {
                try socket.send(packet, to: target)
            } catch {
                lock.lock(); let e = waiting.removeValue(forKey: seq); lock.unlock()
                e?.cont.resume(returning: PingReply(sequence: sequence, ms: nil, note: error.localizedDescription))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0.1, options.timeout)) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let e = self.waiting.removeValue(forKey: seq); self.lock.unlock()
                e?.cont.resume(returning: PingReply(sequence: sequence, ms: nil, note: "Timed out"))
            }
        }
    }

    func close() {
        lock.lock(); running = false; let rest = waiting; waiting = [:]; lock.unlock()
        for (_, e) in rest { e.cont.resume(returning: PingReply(sequence: e.seq, ms: nil, note: "Stopped")) }
        // Give the reader a moment to notice before the descriptor goes away.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [socket] in socket.close() }
    }
}

/// "Ping" by timing a TCP handshake. A refused connection still proves the host answered.
struct TCPPinger: PingProbe {
    let target: IPAddress
    let host: String
    let port: UInt16
    let timeout: Double
    var targetDescription: String { "\(HostResolver.cleanHost(host)) (\(target.urlHost):\(port))" }

    func probe(sequence: Int) async -> PingReply {
        let (r, _) = await TCPProbe.connect(host: target.description, port: port, timeout: timeout)
        switch r {
        case .open(let ms): return PingReply(sequence: sequence, ms: ms)
        case .refused(let ms): return PingReply(sequence: sequence, ms: ms, note: "Port closed (host answered)")
        case .timeout: return PingReply(sequence: sequence, ms: nil, note: "Timed out")
        case .failed(let m): return PingReply(sequence: sequence, ms: nil, note: m)
        }
    }
    func close() {}
}

/// "Ping" by timing an HTTP HEAD request to first byte over a kept-alive connection.
final class HTTPPinger: NSObject, PingProbe, URLSessionTaskDelegate, @unchecked Sendable {
    let url: URL
    let targetDescription: String
    private let session: URLSession
    private let lock = NSLock()
    private var metrics: [Int: URLSessionTaskMetrics] = [:]

    init(host: String, https: Bool, timeout: Double) throws {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://") ? trimmed : "\(https ? "https" : "http")://\(trimmed)"
        guard let u = URL(string: candidate), u.host != nil else { throw NetError("That doesn't look like a web address.") }
        url = u
        targetDescription = u.absoluteString
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeout
        config.httpAdditionalHeaders = ["User-Agent": NetHTTP.userAgent]
        session = URLSession(configuration: config)
        super.init()
    }

    func probe(sequence: Int) async -> PingReply {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        let delegate = MetricsCollector()
        do {
            let (_, resp) = try await session.data(for: req, delegate: delegate)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ms = delegate.ttfb ?? 0
            return PingReply(sequence: sequence, ms: ms, note: "HTTP \(code)")
        } catch {
            return PingReply(sequence: sequence, ms: nil, note: NetHTTP.describe(error))
        }
    }

    func close() { session.invalidateAndCancel() }
}

/// Collects URLSessionTaskMetrics for one task.
final class MetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _metrics: URLSessionTaskMetrics?
    var metrics: URLSessionTaskMetrics? { lock.lock(); defer { lock.unlock() }; return _metrics }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.lock(); _metrics = metrics; lock.unlock()
    }

    /// Request start to first response byte of the last transaction, in ms.
    var ttfb: Double? {
        guard let t = metrics?.transactionMetrics.last, let a = t.requestStartDate, let b = t.responseStartDate else { return nil }
        return b.timeIntervalSince(a) * 1000
    }
}

public enum NetHTTP {
    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1 NexUtility"

    /// Plain-words text for URLSession errors.
    public static func describe(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch ns.code {
        case NSURLErrorTimedOut: return "Timed out"
        case NSURLErrorCannotFindHost: return "Couldn't find the host"
        case NSURLErrorCannotConnectToHost: return "Connection refused"
        case NSURLErrorNotConnectedToInternet: return "No internet connection"
        case NSURLErrorNetworkConnectionLost: return "Connection lost"
        case NSURLErrorSecureConnectionFailed: return "Secure connection failed"
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid: return "The server's certificate isn't trusted"
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return "Plain HTTP is blocked by iOS for this address"
        case NSURLErrorCancelled: return "Cancelled"
        default: return ns.localizedDescription
        }
    }
}
