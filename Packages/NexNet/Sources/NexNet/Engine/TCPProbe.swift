import Foundation
import Network

/// One TCP connect attempt (port scanner, TCP ping, port check, LAN probes).
public enum TCPProbeResult: Sendable, Equatable {
    case open(ms: Double)
    /// The host answered with a reset: it is up, the port is closed.
    case refused(ms: Double)
    /// No answer in time: filtered by a firewall, or the host is down.
    case timeout
    case failed(String)

    public var isOpen: Bool { if case .open = self { return true }; return false }
    public var hostAnswered: Bool { switch self { case .open, .refused: true; default: false } }
    public var ms: Double? { switch self { case .open(let m), .refused(let m): m; default: nil } }
}

public enum TCPProbe {
    /// Connects to host:port and reports the time to connect. With `banner`, reads what the server says first
    /// (or after a short HTTP request for web ports).
    public static func connect(host: String, port: UInt16, timeout: TimeInterval, banner: Bool = false,
                               interface: NWInterface.InterfaceType? = nil) async -> (TCPProbeResult, String?) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return (.failed("Invalid port"), nil) }
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
            tcp.noDelay = true
        }
        if let interface { params.requiredInterfaceType = interface }
        let endpointHost: NWEndpoint.Host = IPAddress(host).map { ip in
            ip.family == .v4 ? .ipv4(IPv4Address(Data(ip.bytes))!) : .ipv6(IPv6Address(Data(ip.bytes))!)
        } ?? NWEndpoint.Host(host)
        let conn = NWConnection(host: endpointHost, port: nwPort, using: params)
        let start = DispatchTime.now()
        let elapsed = { Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000 }
        let queue = DispatchQueue(label: "nexnet.tcp")

        let result: TCPProbeResult = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<TCPProbeResult, Never>) in
                let once = OnceFlag()
                func finish(_ r: TCPProbeResult) {
                    guard once.set() else { return }
                    cont.resume(returning: r)
                }
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(.open(ms: elapsed()))
                    case .waiting(let err), .failed(let err):
                        if case .posix(let code) = err {
                            switch code {
                            case .ECONNREFUSED: finish(.refused(ms: elapsed())); return
                            case .ETIMEDOUT: finish(.timeout); return
                            case .ENETUNREACH, .EHOSTUNREACH: finish(.failed("No route to host")); return
                            default: break
                            }
                        }
                        if case .dns = err { finish(.failed("Couldn't resolve the host")); return }
                        if case .failed = state { finish(.failed(err.localizedDescription)) }
                    case .cancelled: finish(.timeout)
                    default: break
                    }
                }
                conn.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) { finish(.timeout) }
            }
        } onCancel: {
            conn.cancel()
        }

        var bannerText: String?
        if banner, case .open = result {
            bannerText = await readBanner(conn, port: port, host: host)
        }
        conn.cancel()
        return (result, bannerText)
    }

    private static func readBanner(_ conn: NWConnection, port: UInt16, host: String) async -> String? {
        let webPorts: Set<UInt16> = [80, 8000, 8008, 8080, 8081, 8888, 3000, 5000, 9000]
        if webPorts.contains(port) {
            let req = "HEAD / HTTP/1.0\r\nHost: \(host)\r\nUser-Agent: NexUtility\r\n\r\n"
            conn.send(content: Data(req.utf8), completion: .idempotent)
        }
        let data: Data? = await withCheckedContinuation { cont in
            let once = OnceFlag()
            conn.receive(minimumIncompleteLength: 1, maximumLength: 2048) { d, _, _, _ in
                if once.set() { cont.resume(returning: d) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { if once.set() { cont.resume(returning: nil) } }
        }
        guard let data, !data.isEmpty else { return nil }
        return cleanBanner(data)
    }

    /// First meaningful line(s) of a banner, printable characters only.
    public static func cleanBanner(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(2048), as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // HTTP: status line + Server header.
        if let first = lines.first, first.hasPrefix("HTTP/") {
            let server = lines.first { $0.lowercased().hasPrefix("server:") }
            return [first, server].compactMap { $0 }.joined(separator: " · ")
        }
        let printable = lines.prefix(2).joined(separator: " ").unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }
        let s = String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : String(s.prefix(160))
    }
}
