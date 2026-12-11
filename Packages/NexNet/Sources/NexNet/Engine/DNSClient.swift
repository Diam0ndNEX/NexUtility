import Foundation
import Network
import dnssd

/// Where a DNS query goes.
public enum DNSServer: Hashable, Sendable, Codable, Identifiable {
    /// The system resolver (what apps normally use, including VPN and profile DNS).
    case system
    /// Plain DNS to an IP (UDP, TCP fallback).
    case udp(String)
    /// DNS over HTTPS (RFC 8484) to a URL.
    case doh(String)

    public var id: String {
        switch self {
        case .system: "system"
        case .udp(let ip): "udp:\(ip)"
        case .doh(let url): "doh:\(url)"
        }
    }

    public var label: String {
        switch self {
        case .system: return "System"
        case .udp(let ip): return PublicResolver.all.first { $0.ip == ip || $0.ipv6 == ip }?.name ?? ip
        case .doh(let url): return PublicResolver.all.first { $0.doh == url }.map { "\($0.name) (DoH)" } ?? (URL(string: url)?.host ?? url)
        }
    }
}

/// Well-known public resolvers (benchmark, compare, propagation).
public struct PublicResolver: Hashable, Sendable, Identifiable {
    public var id: String { ip }
    public let name: String
    public let ip: String
    public let ipv6: String?
    public let doh: String?
    public let location: String

    public static let all: [PublicResolver] = [
        .init(name: "Cloudflare", ip: "1.1.1.1", ipv6: "2606:4700:4700::1111", doh: "https://cloudflare-dns.com/dns-query", location: "Anycast"),
        .init(name: "Google", ip: "8.8.8.8", ipv6: "2001:4860:4860::8888", doh: "https://dns.google/dns-query", location: "Anycast"),
        .init(name: "Quad9", ip: "9.9.9.9", ipv6: "2620:fe::fe", doh: "https://dns.quad9.net/dns-query", location: "Anycast"),
        .init(name: "AdGuard", ip: "94.140.14.14", ipv6: "2a10:50c0::ad1:ff", doh: "https://dns.adguard-dns.com/dns-query", location: "Anycast"),
        .init(name: "OpenDNS", ip: "208.67.222.222", ipv6: "2620:119:35::35", doh: "https://doh.opendns.com/dns-query", location: "Anycast"),
        .init(name: "Cloudflare Family", ip: "1.1.1.3", ipv6: nil, doh: "https://family.cloudflare-dns.com/dns-query", location: "Anycast"),
        .init(name: "Mullvad", ip: "194.242.2.2", ipv6: nil, doh: "https://dns.mullvad.net/dns-query", location: "Sweden"),
        .init(name: "Control D", ip: "76.76.2.0", ipv6: nil, doh: "https://freedns.controld.com/p0", location: "Anycast"),
        .init(name: "DNS.SB", ip: "185.222.222.222", ipv6: nil, doh: "https://doh.dns.sb/dns-query", location: "Anycast"),
        .init(name: "Level3", ip: "4.2.2.1", ipv6: nil, doh: nil, location: "USA"),
        .init(name: "Yandex", ip: "77.88.8.8", ipv6: nil, doh: nil, location: "Russia"),
        .init(name: "114DNS", ip: "114.114.114.114", ipv6: nil, doh: nil, location: "China"),
        .init(name: "AliDNS", ip: "223.5.5.5", ipv6: nil, doh: "https://dns.alidns.com/dns-query", location: "China"),
        .init(name: "CIRA Canada", ip: "149.112.121.10", ipv6: nil, doh: "https://private.canadianshield.cira.ca/dns-query", location: "Canada"),
        .init(name: "dns0.eu", ip: "193.110.81.0", ipv6: nil, doh: "https://dns0.eu", location: "EU"),
        .init(name: "Quad101", ip: "101.101.101.101", ipv6: nil, doh: "https://dns.twnic.tw/dns-query", location: "Taiwan"),
    ]

    /// The resolvers offered in pickers and the benchmark by default.
    public static let common: [PublicResolver] = Array(all.prefix(5))
}

/// The result of one query.
public struct DNSAnswer: Sendable {
    public let server: DNSServer
    public let message: DNSMessage?
    /// For the system resolver: records only (no full message).
    public let records: [DNSRecord]
    public let ms: Double
    public let transport: String
    public let error: String?

    public var ok: Bool { error == nil }
    public var answers: [DNSRecord] { message?.answers ?? records }
    public var statusText: String {
        if let error { return error }
        if let m = message, m.rcode != 0 { return m.responseCode?.text ?? "Error \(m.rcode)" }
        return answers.isEmpty ? "No records of this type" : "\(answers.count) record\(answers.count == 1 ? "" : "s")"
    }
}

/// Sends DNS queries. The transport is swappable for tests (`DNSClient.transport`).
public enum DNSClient {
    public typealias Transport = @Sendable (_ query: [UInt8], _ server: DNSServer, _ timeout: TimeInterval) async throws -> (reply: [UInt8], transport: String)
    nonisolated(unsafe) public static var transport: Transport = { q, s, t in try await realTransport(query: q, server: s, timeout: t) }
    /// System resolver hook for tests.
    nonisolated(unsafe) public static var systemQuery: @Sendable (_ name: String, _ type: UInt16, _ timeout: TimeInterval) async throws -> [DNSRecord] = { n, t, to in
        try await SystemDNS.query(name: n, type: t, timeout: to)
    }

    public static func query(_ name: String, type: DNSRecordType, server: DNSServer, timeout: TimeInterval = 3, dnssec: Bool = true) async -> DNSAnswer {
        await query(name, typeCode: type.rawValue, server: server, timeout: timeout, dnssec: dnssec)
    }

    public static func query(_ name: String, typeCode: UInt16, server: DNSServer, timeout: TimeInterval = 3, dnssec: Bool = true) async -> DNSAnswer {
        let start = DispatchTime.now().uptimeNanoseconds
        let elapsed = { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
        let qname = normalize(name)
        if case .system = server {
            do {
                let recs = try await systemQuery(qname, typeCode, timeout)
                return DNSAnswer(server: server, message: nil, records: recs, ms: elapsed(), transport: "System", error: nil)
            } catch {
                return DNSAnswer(server: server, message: nil, records: [], ms: elapsed(), transport: "System", error: error.localizedDescription)
            }
        }
        do {
            let id = UInt16.random(in: 0...UInt16.max)
            let q = try DNSWire.query(name: qname, type: typeCode, id: id, dnssecOK: dnssec)
            let (reply, transportName) = try await transport(q, server, timeout)
            let msg = try DNSWire.parse(reply)
            guard msg.id == id || transportName.hasPrefix("DoH") else { throw NetError("The reply didn't match the question.") }
            return DNSAnswer(server: server, message: msg, records: msg.answers, ms: elapsed(), transport: transportName, error: nil)
        } catch let e as DNSParseError {
            return DNSAnswer(server: server, message: nil, records: [], ms: elapsed(), transport: "", error: "Bad reply: \(e.reason)")
        } catch {
            return DNSAnswer(server: server, message: nil, records: [], ms: elapsed(), transport: "", error: error.localizedDescription)
        }
    }

    /// Turns an IP into its reverse name, trims spaces and URLs.
    public static func normalize(_ input: String) -> String {
        let h = HostResolver.cleanHost(input)
        if let ip = IPAddress(h) { return ip.reverseName }
        return h
    }

    // MARK: Real transports

    static func realTransport(query: [UInt8], server: DNSServer, timeout: TimeInterval) async throws -> ([UInt8], String) {
        switch server {
        case .system:
            throw NetError("System queries don't use a transport.")
        case .udp(let ip):
            let reply = try await exchange(query, host: ip, tcp: false, timeout: timeout)
            // Truncated: retry over TCP (RFC 7766).
            if reply.count > 2, reply[2] & 0x02 != 0 {
                return (try await exchange(query, host: ip, tcp: true, timeout: timeout), "TCP")
            }
            return (reply, "UDP")
        case .doh(let url):
            guard let u = URL(string: url) else { throw NetError("Invalid DNS-over-HTTPS address.") }
            var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            req.httpMethod = "POST"
            req.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
            req.setValue("application/dns-message", forHTTPHeaderField: "Accept")
            // DoH uses id 0 for cache friendliness.
            var body = query; body[0] = 0; body[1] = 0
            req.httpBody = Data(body)
            let (data, resp) = try await dohSession.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { throw NetError("DNS-over-HTTPS server answered HTTP \(code).") }
            return (Array(data), "DoH")
        }
    }

    static let dohSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    /// One UDP or TCP exchange with a DNS server on port 53.
    static func exchange(_ query: [UInt8], host: String, tcp: Bool, timeout: TimeInterval) async throws -> [UInt8] {
        let params: NWParameters = tcp ? .tcp : .udp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 53, using: params)
        let queue = DispatchQueue(label: "nexnet.dns")
        defer { conn.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[UInt8], Error>) in
                let once = OnceFlag()
                func finish(_ r: Result<[UInt8], Error>) { if once.set() { cont.resume(with: r) } }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let payload: Data = tcp ? Data([UInt8(query.count >> 8), UInt8(query.count & 0xFF)] + query) : Data(query)
                        conn.send(content: payload, completion: .contentProcessed { err in if let err { finish(.failure(err)) } })
                        if tcp {
                            receiveTCP(conn, finish: finish)
                        } else {
                            conn.receiveMessage { data, _, _, err in
                                if let data { finish(.success(Array(data))) } else { finish(.failure(err ?? NetError("No reply."))) }
                            }
                        }
                    case .failed(let err): finish(.failure(err))
                    case .waiting(let err): if case .posix(.ENETUNREACH) = err { finish(.failure(NetError("Network unreachable."))) }
                    default: break
                    }
                }
                conn.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(NetError.timeout)) }
            }
        } onCancel: { conn.cancel() }
    }

    private static func receiveTCP(_ conn: NWConnection, finish: @escaping (Result<[UInt8], Error>) -> Void) {
        conn.receive(minimumIncompleteLength: 2, maximumLength: 2) { lenData, _, _, err in
            guard let lenData, lenData.count == 2 else { finish(.failure(err ?? NetError("No reply."))); return }
            let len = Int(lenData[lenData.startIndex]) << 8 | Int(lenData[lenData.startIndex + 1])
            conn.receive(minimumIncompleteLength: len, maximumLength: len) { body, _, _, err in
                if let body, body.count == len { finish(.success(Array(body))) } else { finish(.failure(err ?? NetError("Reply cut short."))) }
            }
        }
    }
}

/// Queries through the system resolver with dnssd (DNSServiceQueryRecord), so any record type works
/// and VPN / configuration-profile DNS settings apply.
enum SystemDNS {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var records: [DNSRecord] = []
        var cont: CheckedContinuation<[DNSRecord], Error>?
        var ref: DNSServiceRef?
        let name: String
        let type: UInt16
        init(name: String, type: UInt16) { self.name = name; self.type = type }
        func finish(_ r: Result<[DNSRecord], Error>) {
            lock.lock(); let c = cont; cont = nil; let rf = ref; ref = nil; lock.unlock()
            if let rf { DNSServiceRefDeallocate(rf) }
            c?.resume(with: r)
        }
        func add(_ r: DNSRecord) { lock.lock(); records.append(r); lock.unlock() }
        var snapshot: [DNSRecord] { lock.lock(); defer { lock.unlock() }; return records }
    }

    static let queue = DispatchQueue(label: "nexnet.dnssd")

    static func query(name: String, type: UInt16, timeout: TimeInterval) async throws -> [DNSRecord] {
        let box = Box(name: name, type: type)
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                box.cont = cont
                var ref: DNSServiceRef?
                let ctx = Unmanaged.passRetained(box).toOpaque()
                let flags = DNSServiceFlags(kDNSServiceFlagsReturnIntermediates)
                let err = DNSServiceQueryRecord(&ref, flags, 0, name, type, UInt16(kDNSServiceClass_IN), { _, flags, _, err, fullname, rrtype, _, rdlen, rdata, ttl, context in
                    guard let context else { return }
                    let box = Unmanaged<SystemDNS.Box>.fromOpaque(context).takeUnretainedValue()
                    let code = Int(err)
                    if code == Int(kDNSServiceErr_NoSuchRecord) || code == Int(kDNSServiceErr_NoSuchName) {
                        box.finish(.success(box.snapshot)); return
                    }
                    guard code == Int(kDNSServiceErr_NoError) else { box.finish(.failure(NetError("System resolver error \(code)."))); return }
                    let bytes = rdata.map { Array(UnsafeRawBufferPointer(start: $0, count: Int(rdlen))) } ?? []
                    let n = fullname.map { String(cString: $0) } ?? box.name
                    let value = (try? DNSWire.rdataText(type: rrtype, message: bytes, start: 0, length: bytes.count)) ?? DNSWire.hex(bytes)
                    if UInt32(flags) & UInt32(kDNSServiceFlagsAdd) != 0 {
                        box.add(DNSRecord(name: n.hasSuffix(".") ? n : n + ".", typeCode: rrtype, ttl: ttl, value: value, rdata: bytes))
                    }
                    // Done when the asked-for type arrived and nothing more is queued (CNAMEs come first).
                    if UInt32(flags) & UInt32(kDNSServiceFlagsMoreComing) == 0 && rrtype == box.type {
                        box.finish(.success(box.snapshot))
                    }
                }, ctx)
                guard err == DNSServiceErrorType(kDNSServiceErr_NoError), let ref else {
                    Unmanaged<Box>.fromOpaque(ctx).release()
                    box.finish(.failure(NetError("System resolver error \(err).")))
                    return
                }
                box.ref = ref
                DNSServiceSetDispatchQueue(ref, queue)
                queue.asyncAfter(deadline: .now() + timeout) {
                    let got = box.snapshot
                    box.finish(got.isEmpty ? .failure(NetError.timeout) : .success(got))
                    Unmanaged<Box>.fromOpaque(ctx).release()
                }
            }
        }
    }
}
