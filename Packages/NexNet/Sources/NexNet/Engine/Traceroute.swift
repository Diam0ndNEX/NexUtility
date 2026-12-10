import Foundation

public struct TracerouteOptions: Codable, Sendable, Equatable {
    public enum Probe: String, CaseIterable, Codable, Sendable, Identifiable {
        case icmp, udp
        public var id: String { rawValue }
        public var title: String { rawValue.uppercased() }
    }
    public var host = "one.one.one.one"
    public var probe: Probe = .icmp
    public var maxHops = 30
    public var probesPerHop = 3
    public var timeout = 1.5
    public var resolveNames = true
    public var lookupOwners = true
    public var prefer: HostResolver.Preference = .any
    public init() {}
}

public struct TraceHop: Sendable, Identifiable, Equatable {
    public var id: Int { ttl }
    public let ttl: Int
    /// Responding address per probe (nil = no reply).
    public var addresses: [IPAddress?]
    /// RTT per probe in ms (nil = no reply).
    public var times: [Double?]
    public var hostname: String?
    public var owner: String?
    public var reachedTarget: Bool
    public var note: String?

    public var address: IPAddress? { addresses.compactMap { $0 }.first }
    public var allLost: Bool { times.allSatisfy { $0 == nil } }
    public var stats: LatencyStats { LatencyStats(samples: times) }

    public init(ttl: Int, addresses: [IPAddress?] = [], times: [Double?] = [], hostname: String? = nil, owner: String? = nil,
                reachedTarget: Bool = false, note: String? = nil) {
        self.ttl = ttl; self.addresses = addresses; self.times = times; self.hostname = hostname; self.owner = owner
        self.reachedTarget = reachedTarget; self.note = note
    }
}

/// Answers one probe at a given TTL. The real one uses sockets; tests use a scripted route.
public protocol TraceProber: Sendable {
    func probe(ttl: Int, index: Int) async -> (IPAddress?, Double?, reached: Bool, note: String?)
    func close()
}

public enum TracerouteEngine {
    public typealias Factory = @Sendable (_ target: IPAddress, _ options: TracerouteOptions) throws -> any TraceProber
    nonisolated(unsafe) public static var factory: Factory = { target, options in try SocketTraceProber(target: target, options: options) }

    /// Traces the route, calling `onHop` as each hop finishes (and again when its name/owner arrives).
    public static func run(target: IPAddress, options: TracerouteOptions, onHop: @escaping @Sendable (TraceHop) -> Void) async throws -> [TraceHop] {
        let prober = try factory(target, options)
        defer { prober.close() }
        var hops: [TraceHop] = []
        var silentInARow = 0
        for ttl in 1...max(1, min(64, options.maxHops)) {
            try Task.checkCancellation()
            var hop = TraceHop(ttl: ttl)
            for i in 0..<max(1, min(5, options.probesPerHop)) {
                let (addr, ms, reached, note) = await prober.probe(ttl: ttl, index: i)
                hop.addresses.append(addr)
                hop.times.append(ms)
                if reached { hop.reachedTarget = true }
                if let note { hop.note = note }
            }
            onHop(hop)
            hops.append(hop)
            if hop.reachedTarget { break }
            silentInARow = hop.allLost ? silentInARow + 1 : 0
            // Ten silent hops in a row: the target or path drops probes; stop instead of waiting for 30.
            if silentInARow >= 10 { break }
        }
        // Names and owners after the trace, in parallel, so the trace itself stays fast.
        if options.resolveNames || options.lookupOwners {
            await withTaskGroup(of: TraceHop.self) { group in
                for hop in hops {
                    guard let ip = hop.address else { continue }
                    group.addTask {
                        var h = hop
                        if options.resolveNames { h.hostname = await HostResolver.reverse(ip) }
                        if options.lookupOwners, !ip.isPrivate, !ip.isLinkLocal, !ip.isLoopback {
                            h.owner = await ASNLookup.lookup(ip)?.summary
                        }
                        return h
                    }
                }
                for await h in group {
                    if let i = hops.firstIndex(where: { $0.ttl == h.ttl }) { hops[i] = h }
                    onHop(h)
                }
            }
        }
        return hops
    }

    /// Plain-text table for copy and reports.
    public static func text(hops: [TraceHop], target: String) -> String {
        var lines = ["Traceroute to \(target)"]
        for h in hops {
            let times = h.times.map { $0.map { String(format: "%.1f ms", $0) } ?? "*" }.joined(separator: "  ")
            var line = String(format: "%2d  ", h.ttl)
            if let a = h.address { line += (h.hostname.map { "\($0) (\(a))" } ?? a.description) + "  " } else { line += "*  " }
            line += times
            if let o = h.owner { line += "  [\(o)]" }
            if let n = h.note { line += "  \(n)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/// Real traceroute: ICMP echo or UDP datagrams with rising TTL, answers read from an ICMP socket.
final class SocketTraceProber: TraceProber, @unchecked Sendable {
    private let target: IPAddress
    private let options: TracerouteOptions
    private let icmp: ICMPSocket
    private let udp: UDPProbeSocket?
    private let identifier = UInt16.random(in: 1...0xFFFE)
    private var sequence: UInt16 = 0

    init(target: IPAddress, options: TracerouteOptions) throws {
        self.target = target
        self.options = options
        icmp = try ICMPSocket(family: target.family)
        udp = options.probe == .udp ? try UDPProbeSocket(family: target.family) : nil
    }

    func close() { icmp.close() }

    func probe(ttl: Int, index: Int) async -> (IPAddress?, Double?, reached: Bool, note: String?) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                cont.resume(returning: probeBlocking(ttl: ttl))
            }
        }
    }

    private func probeBlocking(ttl: Int) -> (IPAddress?, Double?, reached: Bool, note: String?) {
        sequence &+= 1
        let seq = sequence
        let udpPort = UInt16(33434 + Int(seq % 1000))
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            if let udp {
                udp.setTTL(ttl)
                try udp.send([UInt8](repeating: 0x40, count: 32), to: target, port: udpPort)
            } else {
                icmp.setTTL(ttl)
                try icmp.send(ICMPPacket.echoRequest(v6: target.family == .v6, identifier: identifier, sequence: seq, payloadSize: 32), to: target)
            }
        } catch {
            return (nil, nil, false, error.localizedDescription)
        }
        let deadline = Double(start) / 1e9 + options.timeout
        while true {
            let remaining = deadline - Double(DispatchTime.now().uptimeNanoseconds) / 1e9
            guard remaining > 0, let (data, from) = icmp.receive(timeout: remaining) else { return (nil, nil, false, nil) }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            guard let p = icmp.parse(data) else { continue }
            let mine: Bool = udp != nil ? p.quotedUDPPort == udpPort : (p.identifier == identifier && p.sequence == seq)
            guard mine else { continue }
            switch p.kind {
            case .echoReply: return (from ?? target, ms, true, nil)
            case .timeExceeded: return (from, ms, false, nil)
            case .unreachable(let code):
                // UDP mode: "port unreachable" from the target is the normal end of the trace.
                let isEnd = from == target
                let portUnreachable = (target.family == .v4 && code == 3) || (target.family == .v6 && code == 4)
                return (from, ms, isEnd, isEnd && portUnreachable ? nil : ICMPPacket.unreachableText(code: code, v6: target.family == .v6))
            case .other: continue
            }
        }
    }
}
