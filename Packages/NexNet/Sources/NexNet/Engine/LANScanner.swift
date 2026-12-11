import Foundation
import NexCore
import Network
import Darwin

/// A device found on the local network.
public struct LANDevice: Sendable, Identifiable, Equatable, Codable {
    public var id: String { ip }
    public var ip: String
    public var hostname: String?
    public var bonjourNames: [String] = []
    public var services: [String] = []
    public var openPorts: [UInt16] = []
    public var upnp: String?
    public var netbios: String?
    public var latency: Double?
    public var isGateway = false
    public var isThisDevice = false
    public var firstSeen: Date = Date()
    public var lastSeen: Date = Date()
    public var isNew = false

    public var displayName: String {
        if isThisDevice { return "This device" }
        if let n = bonjourNames.first { return n }
        if let u = upnp { return u }
        if let h = hostname { return h.replacingOccurrences(of: ".local.", with: "").replacingOccurrences(of: ".local", with: "") }
        if let n = netbios { return n }
        return isGateway ? "Router" : ip
    }

    /// A guess at what kind of device this is, from its services, ports and names.
    public var kind: LANDeviceKind { LANDeviceKind.guess(self) }

    public var sortKey: UInt32 { IPAddress(ip)?.v4Value ?? .max }
}

public enum LANDeviceKind: String, Sendable, Codable {
    case router = "Router", apple = "Apple device", computer = "Computer", phone = "Phone or tablet", printer = "Printer",
         tv = "TV or media player", speaker = "Speaker", nas = "Storage (NAS)", camera = "Camera", smartHome = "Smart home",
         gameConsole = "Game console", server = "Server", unknown = "Device"

    public var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .apple: "applelogo"
        case .computer: "desktopcomputer"
        case .phone: "iphone"
        case .printer: "printer"
        case .tv: "tv"
        case .speaker: "hifispeaker"
        case .nas: "externaldrive.connected.to.line.below"
        case .camera: "web.camera"
        case .smartHome: "homekit"
        case .gameConsole: "gamecontroller"
        case .server: "server.rack"
        case .unknown: "questionmark.square.dashed"
        }
    }

    static func guess(_ d: LANDevice) -> LANDeviceKind {
        if d.isGateway { return .router }
        let names = (d.bonjourNames + [d.hostname, d.upnp, d.netbios].compactMap { $0 }).joined(separator: " ").lowercased()
        let s = Set(d.services)
        let ports = Set(d.openPorts)
        if s.contains("_ipp._tcp") || s.contains("_printer._tcp") || ports.contains(9100) || ports.contains(631) || names.contains("printer") { return .printer }
        if names.contains("playstation") || names.contains("xbox") || names.contains("nintendo") { return .gameConsole }
        if s.contains("_googlecast._tcp") || names.contains("tv") || names.contains("roku") || names.contains("fire") || names.contains("chromecast") || ports.contains(8009) { return .tv }
        if names.contains("sonos") || names.contains("homepod") || names.contains("speaker") || names.contains("echo") { return .speaker }
        if names.contains("synology") || names.contains("qnap") || names.contains("diskstation") || names.contains("nas") { return .nas }
        if names.contains("camera") || names.contains("cam") || ports.contains(554) { return .camera }
        if s.contains("_homekit._tcp") || s.contains("_hap._tcp") || names.contains("hue") || names.contains("shelly") || names.contains("tasmota") || ports.contains(1883) || ports.contains(8123) { return .smartHome }
        if names.contains("iphone") || names.contains("ipad") || names.contains("android") || names.contains("galaxy") || names.contains("pixel") || ports.contains(62078) { return .phone }
        if s.contains("_airplay._tcp") || s.contains("_companion-link._tcp") || s.contains("_raop._tcp") || s.contains("_device-info._tcp") || names.contains("macbook") || names.contains("imac") || names.contains("apple") { return .apple }
        if s.contains("_smb._tcp") || s.contains("_ssh._tcp") || s.contains("_afpovertcp._tcp") || ports.contains(445) || ports.contains(3389) || ports.contains(22) || names.contains("desktop") || names.contains("laptop") || names.contains("pc") { return .computer }
        if ports.contains(80) || ports.contains(443) { return .server }
        return .unknown
    }
}

public struct LANScanOptions: Codable, Sendable, Equatable {
    public var subnet = ""          // empty = the Wi-Fi subnet
    public var probePorts: [UInt16] = [80, 443, 22, 445, 139, 62078, 7000, 8080, 5000, 548, 631, 9100, 8009, 1883, 554, 3389, 5353]
    public var timeout = 1.0
    public var concurrency = 96
    public var bonjour = true
    public var ssdp = true
    public var netbios = true
    public var ping = true
    public init() {}
}

/// Discovers devices on the local subnet: ICMP sweep, TCP probes (a reset still means "someone is there"),
/// Bonjour, SSDP/UPnP, NetBIOS names and reverse DNS. iOS hides the ARP table, so MAC addresses are unknown.
public enum LANScanner {
    public enum Event: Sendable {
        case progress(Double, String)
        case device(LANDevice)
        case note(String)
    }

    /// Bonjour and SSDP need com.apple.developer.networking.multicast in the signed app.
    public static var multicastAllowed: Bool { Entitlements.bool("com.apple.developer.networking.multicast") }

    public static func localSubnet() -> (IPAddress, IPv4Subnet)? {
        guard let iface = Interfaces.wifiIPv4(), let mask = iface.netmask, let sub = IPv4Subnet(address: iface.address, netmask: mask) else { return nil }
        return (iface.address, sub)
    }

    public static func scan(options: LANScanOptions, onEvent: @escaping @Sendable (Event) -> Void) async throws -> [LANDevice] {
        let me: IPAddress?
        let subnet: IPv4Subnet
        if !options.subnet.isEmpty {
            guard let s = IPv4Subnet(cidr: options.subnet) else { throw NetError("Use the form 192.168.1.0/24.") }
            subnet = s
            me = localSubnet()?.0
        } else {
            guard let (ip, s) = localSubnet() else { throw NetError("Connect to Wi-Fi (or a wired network) to scan it.") }
            me = ip
            subnet = s
        }
        let hosts = subnet.hosts(limit: 1024, around: me)
        if subnet.hostCount > hosts.count {
            onEvent(.note("The network has \(subnet.hostCount) addresses; scanning the \(hosts.count) around this device."))
        }
        if !multicastAllowed && (options.bonjour || options.ssdp) {
            onEvent(.note("This install has no multicast permission, so names from Bonjour and UPnP are skipped. Devices are found by probing each address."))
        }
        let gateway = Interfaces.defaultGatewayV4()
        let store = DeviceStore()
        if let me { await store.update(me.description) { $0.isThisDevice = true; $0.hostname = ProcessInfo.processInfo.hostName } }
        if let gateway, subnet.contains(gateway) { await store.update(gateway.description) { $0.isGateway = true } }

        // Passive discovery runs alongside the sweep.
        let passive = Task {
            await withTaskGroup(of: Void.self) { g in
                // Without the multicast entitlement iOS blocks mDNS and SSDP (and browsing can hang): unicast only.
                if options.bonjour && LANScanner.multicastAllowed {
                    g.addTask {
                        let found = await BonjourBrowser.browse(seconds: 6)
                        for f in found {
                            for ip in f.addresses where ip.family == .v4 && subnet.contains(ip) {
                                let d = await store.update(ip.description) { d in
                                    if !d.bonjourNames.contains(f.name) { d.bonjourNames.append(f.name) }
                                    if !d.services.contains(f.type) { d.services.append(f.type) }
                                }
                                onEvent(.device(d))
                            }
                        }
                    }
                }
                if options.ssdp && LANScanner.multicastAllowed {
                    g.addTask {
                        let found = await SSDP.discover(seconds: 4)
                        if found.isEmpty { return }
                        for f in found where subnet.contains(f.ip) {
                            let d = await store.update(f.ip.description) { d in d.upnp = f.friendlyName ?? d.upnp }
                            onEvent(.device(d))
                        }
                    }
                }
            }
        }

        // Active sweep.
        let total = Double(hosts.count)
        let counter = Counter()
        let limit = max(8, min(options.concurrency, 128))
        let pinger: ICMPSweeper? = options.ping ? (try? ICMPSweeper()) : nil
        defer { pinger?.close() }
        await withTaskGroup(of: Void.self) { group in
            var it = hosts.makeIterator()
            var running = 0
            func add() -> Bool {
                guard let ip = it.next() else { return false }
                group.addTask {
                    if Task.isCancelled { return }
                    if let ms = await probeHost(ip, ports: options.probePorts, timeout: options.timeout, pinger: pinger) {
                        let d = await store.update(ip.description) { d in
                            d.latency = ms.latency
                            for p in ms.open where !d.openPorts.contains(p) { d.openPorts.append(p) }
                            d.openPorts.sort()
                        }
                        onEvent(.device(d))
                    }
                    let n = await counter.increment()
                    if n % 8 == 0 || n == Int(total) { onEvent(.progress(Double(n) / total, "Checked \(n) of \(Int(total)) addresses")) }
                }
                return true
            }
            while running < limit, add() { running += 1 }
            while await group.next() != nil {
                if Task.isCancelled { group.cancelAll(); continue }
                _ = add()
            }
        }
        try Task.checkCancellation()
        onEvent(.progress(1, "Looking up names…"))
        await passive.value

        // Names for everything found.
        let found = await store.all()
        await withTaskGroup(of: Void.self) { group in
            for d in found {
                guard let ip = IPAddress(d.ip) else { continue }
                group.addTask {
                    let name = d.hostname == nil ? await HostResolver.reverse(ip, timeout: 2) : nil
                    let nb = options.netbios && d.netbios == nil ? await NetBIOS.name(of: ip) : nil
                    guard name != nil || nb != nil else { return }
                    let u = await store.update(d.ip) { x in
                        if let name, x.hostname == nil, name != d.ip { x.hostname = name }
                        if let nb { x.netbios = nb }
                    }
                    onEvent(.device(u))
                }
            }
        }
        return await store.all().sorted { $0.sortKey < $1.sortKey }
    }

    struct ProbeHit: Sendable { var latency: Double?; var open: [UInt16] }

    /// A host counts as present when it answers ICMP or any TCP port answers (open or reset).
    static func probeHost(_ ip: IPAddress, ports: [UInt16], timeout: TimeInterval, pinger: ICMPSweeper?) async -> ProbeHit? {
        await withTaskGroup(of: (Double?, UInt16?, Bool).self) { group in
            if let pinger {
                group.addTask { let ms = await pinger.ping(ip, timeout: timeout); return (ms, nil, ms != nil) }
            }
            for p in ports.prefix(8) {
                group.addTask {
                    let (r, _) = await TCPProbe.connect(host: ip.description, port: p, timeout: timeout)
                    return (r.ms, r.isOpen ? p : nil, r.hostAnswered)
                }
            }
            var hit = ProbeHit(latency: nil, open: [])
            var answered = false
            for await (ms, open, ok) in group {
                if ok { answered = true }
                if let ms { hit.latency = min(hit.latency ?? .greatestFiniteMagnitude, ms) }
                if let open { hit.open.append(open) }
            }
            return answered ? hit : nil
        }
    }

    // MARK: Known devices (highlight new ones)

    public static func markNew(_ devices: [LANDevice], known: Set<String>) -> [LANDevice] {
        guard !known.isEmpty else { return devices }
        return devices.map { var d = $0; d.isNew = !known.contains(d.ip) && !d.isThisDevice; return d }
    }
}

actor DeviceStore {
    private var devices: [String: LANDevice] = [:]
    @discardableResult
    func update(_ ip: String, _ change: @Sendable (inout LANDevice) -> Void) -> LANDevice {
        var d = devices[ip] ?? LANDevice(ip: ip)
        change(&d)
        d.lastSeen = Date()
        devices[ip] = d
        return d
    }
    func all() -> [LANDevice] { Array(devices.values) }
}

actor Counter {
    private var n = 0
    func increment() -> Int { n += 1; return n }
}

/// One shared ICMP socket for sweeping many hosts at once.
final class ICMPSweeper: @unchecked Sendable {
    private let socket: ICMPSocket
    private let identifier = UInt16.random(in: 1...0xFFFE)
    private let lock = NSLock()
    private var waiting: [UInt16: (IPAddress, UInt64, CheckedContinuation<Double?, Never>)] = [:]
    private var seq: UInt16 = 0
    private var running = true

    init() throws {
        socket = try ICMPSocket(family: .v4)
        Thread { [weak self] in self?.loop() }.start()
    }

    private func loop() {
        while true {
            lock.lock(); let go = running; lock.unlock()
            guard go else { return }
            guard let (data, from) = socket.receive(timeout: 0.25), let p = socket.parse(data), p.kind == .echoReply, p.identifier == identifier else { continue }
            let now = DispatchTime.now().uptimeNanoseconds
            lock.lock()
            let e = waiting[p.sequence]
            if let e, from == nil || from == e.0 { waiting[p.sequence] = nil } else { lock.unlock(); continue }
            lock.unlock()
            if let e { e.2.resume(returning: Double(now - e.1) / 1_000_000) }
        }
    }

    func ping(_ ip: IPAddress, timeout: TimeInterval) async -> Double? {
        await withCheckedContinuation { cont in
            lock.lock()
            seq &+= 1
            let s = seq
            waiting[s] = (ip, DispatchTime.now().uptimeNanoseconds, cont)
            lock.unlock()
            do { try socket.send(ICMPPacket.echoRequest(v6: false, identifier: identifier, sequence: s, payloadSize: 16), to: ip) } catch {
                lock.lock(); let e = waiting.removeValue(forKey: s); lock.unlock()
                e?.2.resume(returning: nil); return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let e = self.waiting.removeValue(forKey: s); self.lock.unlock()
                e?.2.resume(returning: nil)
            }
        }
    }

    func close() {
        lock.lock(); running = false; let rest = waiting; waiting = [:]; lock.unlock()
        rest.values.forEach { $0.2.resume(returning: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [socket] in socket.close() }
    }
}

/// Bonjour (mDNS) browsing for the service types declared in Info.plist (NSBonjourServices).
public enum BonjourBrowser {
    public struct Found: Sendable { public let name: String; public let type: String; public let addresses: [IPAddress] }

    public static let serviceTypes = ["_http._tcp", "_https._tcp", "_ssh._tcp", "_smb._tcp", "_airplay._tcp", "_raop._tcp", "_printer._tcp",
                                      "_ipp._tcp", "_googlecast._tcp", "_companion-link._tcp", "_homekit._tcp", "_device-info._tcp",
                                      "_sftp-ssh._tcp", "_afpovertcp._tcp"]

    /// Browses for `seconds`, then resolves each result to addresses.
    public static func browse(seconds: TimeInterval) async -> [Found] {
        let results = await withTaskGroup(of: [(String, String, NWEndpoint)].self) { group in
            for type in serviceTypes {
                group.addTask { await browseType(type, seconds: seconds) }
            }
            var all: [(String, String, NWEndpoint)] = []
            for await r in group { all += r }
            return all
        }
        return await withTaskGroup(of: Found?.self) { group in
            for (name, type, endpoint) in results.prefix(120) {
                group.addTask {
                    let ips = await resolve(endpoint)
                    return ips.isEmpty ? nil : Found(name: name, type: type, addresses: ips)
                }
            }
            var out: [Found] = []
            for await f in group { if let f { out.append(f) } }
            return out
        }
    }

    static func browseType(_ type: String, seconds: TimeInterval) async -> [(String, String, NWEndpoint)] {
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
        let box = ResultsBox()
        browser.browseResultsChangedHandler = { results, _ in
            box.set(results.compactMap { r in
                if case .service(let name, _, _, _) = r.endpoint { return (name, type, r.endpoint) }
                return nil
            })
        }
        browser.start(queue: DispatchQueue(label: "nexnet.bonjour"))
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        browser.cancel()
        return box.get()
    }

    final class ResultsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v: [(String, String, NWEndpoint)] = []
        func set(_ x: [(String, String, NWEndpoint)]) { lock.lock(); v = x; lock.unlock() }
        func get() -> [(String, String, NWEndpoint)] { lock.lock(); defer { lock.unlock() }; return v }
    }

    /// Resolves a Bonjour service by connecting; the connected path tells us the remote address.
    static func resolve(_ endpoint: NWEndpoint) async -> [IPAddress] {
        let params = NWParameters.tcp
        params.preferNoProxies = true
        let conn = NWConnection(to: endpoint, using: params)
        let ips: [IPAddress] = await withCheckedContinuation { cont in
            let once = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready, .preparing:
                    if case .ready = state, let remote = conn.currentPath?.remoteEndpoint, case .hostPort(let host, _) = remote {
                        if once.set() { cont.resume(returning: hostIPs(host)) }
                    }
                case .failed, .cancelled:
                    if once.set() { cont.resume(returning: []) }
                case .waiting:
                    if let remote = conn.currentPath?.remoteEndpoint, case .hostPort(let host, _) = remote, once.set() { cont.resume(returning: hostIPs(host)) }
                default: break
                }
            }
            conn.start(queue: DispatchQueue(label: "nexnet.bonjour.resolve"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if once.set() { cont.resume(returning: []) } }
        }
        conn.cancel()
        return ips
    }

    static func hostIPs(_ host: NWEndpoint.Host) -> [IPAddress] {
        switch host {
        case .ipv4(let a): return IPAddress(bytes: Array(a.rawValue)).map { [$0] } ?? []
        case .ipv6(let a): return IPAddress(bytes: Array(a.rawValue)).map { [$0] } ?? []
        default: return []
        }
    }
}

/// SSDP (UPnP) discovery: one M-SEARCH to 239.255.255.250:1900. Sending to a multicast group needs the
/// multicast entitlement on iOS; without it this quietly finds nothing.
public enum SSDP {
    public struct Found: Sendable { public let ip: IPAddress; public let server: String?; public let location: String?; public var friendlyName: String? }

    public static func parseResponse(_ text: String) -> (server: String?, location: String?, st: String?) {
        var h: [String: String] = [:]
        for line in text.components(separatedBy: "\r\n") {
            guard let c = line.firstIndex(of: ":") else { continue }
            h[line[..<c].lowercased().trimmingCharacters(in: .whitespaces)] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        return (h["server"], h["location"], h["st"])
    }

    public static func discover(seconds: TimeInterval) async -> [Found] {
        let raw: [Found] = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: discoverBlocking(seconds: seconds))
            }
        }
        return await raw.asyncMapNames()
    }

    static func discoverBlocking(seconds: TimeInterval) -> [Found] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\nUSER-AGENT: iOS/27 UPnP/1.1 NexUtility/1\r\n\r\n"
        let target = IPAddress("239.255.255.250")!
        let sent = target.withSockAddr(port: 1900) { sa, len in Array(msg.utf8).withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
        guard sent > 0 else { return [] }
        var out: [String: Found] = [:]
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(max(1, end.timeIntervalSinceNow * 1000))) > 0 else { break }
            var buf = [UInt8](repeating: 0, count: 4096)
            var storage = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in buf.withUnsafeMutableBytes { recvfrom(fd, $0.baseAddress, $0.count, 0, sa, &len) } } }
            guard n > 0, let ip = withUnsafePointer(to: &storage, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { IPAddress(sockaddr: $0) } }) else { continue }
            let r = parseResponse(String(decoding: buf[0..<n], as: UTF8.self))
            if out[ip.description] == nil || out[ip.description]?.location == nil {
                out[ip.description] = Found(ip: ip, server: r.server, location: r.location, friendlyName: nil)
            }
        }
        return Array(out.values)
    }

    /// Reads <friendlyName> from a UPnP device description.
    public static func friendlyName(fromXML xml: String) -> String? {
        guard let a = xml.range(of: "<friendlyName>"), let b = xml.range(of: "</friendlyName>", range: a.upperBound..<xml.endIndex) else { return nil }
        let name = xml[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name.replacingOccurrences(of: "&amp;", with: "&")
    }
}

extension Array where Element == SSDP.Found {
    /// Fetches each device's description for its friendly name.
    func asyncMapNames() async -> [SSDP.Found] {
        await withTaskGroup(of: SSDP.Found.self) { group in
            for f in self {
                group.addTask {
                    var f = f
                    if let loc = f.location, let url = URL(string: loc) {
                        var req = URLRequest(url: url, timeoutInterval: 3)
                        req.setValue("NexUtility", forHTTPHeaderField: "User-Agent")
                        if let (data, _) = try? await URLSession.shared.data(for: req) {
                            f.friendlyName = SSDP.friendlyName(fromXML: String(decoding: data, as: UTF8.self))
                        }
                    }
                    if f.friendlyName == nil, let s = f.server { f.friendlyName = s.split(separator: " ").last.map(String.init) }
                    return f
                }
            }
            var out: [SSDP.Found] = []
            for await f in group { out.append(f) }
            return out
        }
    }
}

/// NetBIOS node status (UDP 137 unicast): the Windows / Samba name of a host.
public enum NetBIOS {
    public static let statusQuery: [UInt8] = {
        var q: [UInt8] = [0x13, 0x37, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x43, 0x4B]
        q += [UInt8](repeating: 0x41, count: 30)
        q += [0x00, 0x00, 0x21, 0x00, 0x01]
        return q
    }()

    /// First unique workstation name (suffix 0x00) in a node status reply.
    public static func parseStatus(_ b: [UInt8]) -> String? {
        // Header 12 + name 34 + type/class 4 + ttl 4 + rdlength 2 = 56, then the name count.
        guard b.count > 57 else { return nil }
        let count = Int(b[56])
        var o = 57
        for _ in 0..<count {
            guard o + 18 <= b.count else { break }
            let name = String(decoding: b[o..<(o + 15)], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
            let suffix = b[o + 15]
            let flags = UInt16(b[o + 16]) << 8 | UInt16(b[o + 17])
            let group = flags & 0x8000 != 0
            if suffix == 0x00, !group, !name.isEmpty { return name }
            o += 18
        }
        return nil
    }

    public static func name(of ip: IPAddress, timeout: TimeInterval = 1) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                guard fd >= 0 else { cont.resume(returning: nil); return }
                defer { close(fd) }
                let sent = ip.withSockAddr(port: 137) { sa, len in statusQuery.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
                guard sent > 0 else { cont.resume(returning: nil); return }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&pfd, 1, Int32(timeout * 1000)) > 0 else { cont.resume(returning: nil); return }
                var buf = [UInt8](repeating: 0, count: 1024)
                let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                cont.resume(returning: n > 0 ? parseStatus(Array(buf[0..<n])) : nil)
            }
        }
    }
}

/// Wake-on-LAN magic packets.
public enum WakeOnLAN {
    /// Parses "AA:BB:CC:DD:EE:FF", "aa-bb-cc-dd-ee-ff", "aabb.ccdd.eeff" or "AABBCCDDEEFF".
    public static func parseMAC(_ s: String) -> [UInt8]? {
        let hex = s.filter { $0.isHexDigit }
        guard hex.count == 12, s.filter({ !$0.isHexDigit && ![":", "-", ".", " "].contains($0) }).isEmpty else { return nil }
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        return out
    }

    public static func formatMAC(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: ":") }

    public static func magicPacket(mac: [UInt8], password: [UInt8]? = nil) -> [UInt8] {
        var p = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { p += mac }
        if let password, password.count == 4 || password.count == 6 { p += password }
        return p
    }

    /// Sends the packet to the subnet broadcast address (and an optional unicast IP) on the given port.
    /// Returns what was sent and any errors in plain words.
    public static func send(mac: [UInt8], port: UInt16 = 9, target: String? = nil, password: [UInt8]? = nil) throws -> [String] {
        let packet = magicPacket(mac: mac, password: password)
        var destinations: [IPAddress] = []
        if let t = target?.trimmingCharacters(in: .whitespaces), !t.isEmpty {
            guard let ip = IPAddress(t), ip.family == .v4 else { throw NetError("Enter an IPv4 address or leave it empty.") }
            destinations.append(ip)
        }
        if let (_, subnet) = LANScanner.localSubnet() { destinations.append(subnet.broadcastAddress) }
        destinations.append(IPAddress("255.255.255.255")!)
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw NetError.posix(errno, "Couldn't open a socket") }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var log: [String] = []
        var anyOK = false
        for d in destinations {
            let n = d.withSockAddr(port: port) { sa, len in packet.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
            if n > 0 { anyOK = true; log.append("Sent to \(d):\(port)") }
            else { log.append("\(d): \(String(cString: strerror(errno)))") }
        }
        guard anyOK else {
            throw NetError("iOS blocked the broadcast. Broadcasts need the multicast permission, which this install may lack. Type the device's IP address to send it directly.")
        }
        return log
    }
}
