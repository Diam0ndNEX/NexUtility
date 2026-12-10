import SwiftUI
import CoreLocation
import NexCore
import NexUI

public enum IPInfoTool {
    public static let id = "network.ip-info"
    public static let info = ToolInfo(
        id: id, title: "IP Info",
        subtitle: "Public IPv4 and IPv6, provider, location, local addresses, router, subnet, Wi-Fi and VPN status",
        symbol: "network", category: .network,
        keywords: ["ip address", "my ip", "what is my ip", "public ip", "local ip", "isp", "asn", "gateway", "router ip", "subnet", "netmask",
                   "wifi name", "ssid", "vpn", "cgnat", "interfaces"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { IPInfoView() } }
}

@MainActor
final class WiFiNameAuthorizer: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var cont: CheckedContinuation<Void, Never>?
    override init() { super.init(); manager.delegate = self }
    var authorized: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) }
    var canAsk: Bool { manager.authorizationStatus == .notDetermined }
    func request() async {
        guard canAsk else { return }
        await withCheckedContinuation { c in cont = c; manager.requestWhenInUseAuthorization() }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            guard m.authorizationStatus != .notDetermined else { return }
            cont?.resume(); cont = nil
        }
    }
}

struct IPInfoView: View {
    @State private var v4: PublicIPInfo?
    @State private var v6: PublicIPInfo?
    @State private var loading = false
    @State private var path: PathSnapshot?
    @State private var locals: [InterfaceAddress] = []
    @State private var gateway: IPAddress?
    @State private var wifiName: String?
    @State private var wifiNote: String?
    @State private var auth = WiFiNameAuthorizer()

    var body: some View {
        ToolScreen(runTitle: "Refresh", run: { await load() }) {
            if let p = path {
                LabeledContent("Connection", value: p.summary)
                if p.isExpensive { LabeledContent("Metered", value: "Yes") }
                if p.isConstrained { LabeledContent("Low Data Mode", value: "On") }
            }
            if path?.primary == .wifi {
                if let wifiName { LabeledContent("Wi-Fi network", value: wifiName) }
                else if let wifiNote { Text(wifiNote).font(.caption).foregroundStyle(.secondary) }
                else if auth.canAsk { Button { Task { await auth.request(); await loadWiFiName() } } label: { Label("Show Wi-Fi Name", systemImage: "wifi") } }
            }
        } result: {
            if loading && v4 == nil && v6 == nil { ProgressView("Looking up your public address…") }
            publicBlock("Public IPv4", v4)
            publicBlock("Public IPv6", v6)
            if !loading && v6 == nil && v4 != nil { Text("No public IPv6 address: your provider or router doesn't offer IPv6.").font(.caption).foregroundStyle(.secondary) }
            if let g = gateway { ValueRow("Router (gateway)", g.description) }
            ForEach(groupedLocals) { group in
                let name = group.id, addrs = group.addrs
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(InterfaceKind(name: name).rawValue) · \(name)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(addrs) { a in
                        HStack {
                            Text(a.address.description + (a.prefixLength.map { "/\($0)" } ?? "")).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            Text(tag(a)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let s = LANScanner.localSubnet()?.1 {
                ValueRow("Subnet", "\(s) · mask \(s.netmaskAddress) · \(s.hostCount) hosts")
            }
            if v4 != nil || !locals.isEmpty { ReportExportButtons(report: { report }) }
        }
        .task { if DemoMode.isActive { loadDemo() } else { await load() } }
    }

    struct LocalGroup: Identifiable { let id: String; let addrs: [InterfaceAddress] }
    private var groupedLocals: [LocalGroup] {
        let relevant = locals.filter { !$0.isLoopback && $0.isUp && ![.other].contains($0.kind) }
        let names = Array(Set(relevant.map(\.name))).sorted { a, b in order(a) < order(b) }
        return names.map { n in LocalGroup(id: n, addrs: relevant.filter { $0.name == n }.sorted { $0.address < $1.address }) }
    }
    private func order(_ n: String) -> String { "\(["en0": 0][n] ?? (n.hasPrefix("pdp") ? 1 : 2))\(n)" }

    private func tag(_ a: InterfaceAddress) -> String {
        if a.address.family == .v4 { return a.address.isPrivate ? (a.address.isCGNAT ? "CGNAT" : "private") : a.address.isLinkLocal ? "link-local" : "public" }
        return a.address.isLinkLocal ? "link-local" : a.address.isGlobalV6 ? "global" : a.address.isPrivate ? "unique local" : "IPv6"
    }

    @ViewBuilder private func publicBlock(_ title: String, _ i: PublicIPInfo?) -> some View {
        if let i {
            VStack(alignment: .leading, spacing: 6) {
                ValueRow(title, i.ip)
                let place = [i.city, i.region, i.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
                if !place.isEmpty { LabeledContent("Approximate location", value: place).font(.callout) }
                if let org = i.org { LabeledContent("Provider", value: [i.asn, org].compactMap { $0 }.joined(separator: " · ")).font(.callout) }
                if let tz = i.timezone { LabeledContent("Time zone", value: tz).font(.callout) }
                if i.warp { Label("Traffic goes through Cloudflare WARP / iCloud Private Relay.", systemImage: "lock.shield").font(.caption) }
                if let ip = IPAddress(i.ip), ip.family == .v4, locals.contains(where: { $0.address.isCGNAT }) {
                    Label("Your provider uses CGNAT: the public address is shared, so incoming connections (port forwarding) can't work.", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var report: NetReport {
        var pub: [(String, String)] = []
        for i in [v4, v6].compactMap({ $0 }) {
            pub.append((i.family.rawValue, i.ip))
            if let o = i.org { pub.append(("Provider", [i.asn, o].compactMap { $0 }.joined(separator: " "))) }
            let place = [i.city, i.region, i.country].compactMap { $0 }.joined(separator: ", ")
            if !place.isEmpty { pub.append(("Location", place)) }
        }
        var local: [(String, String)] = groupedLocals.flatMap { g in g.addrs.map { ("\(g.id) (\(InterfaceKind(name: g.id).rawValue))", $0.address.description + ($0.prefixLength.map { "/\($0)" } ?? "")) } }
        if let g = gateway { local.append(("Router", g.description)) }
        return NetReport(title: "IP information", sections: [.init("Connection", [("Type", path?.summary ?? "–"), ("Wi-Fi", wifiName ?? "–")]), .init("Public", pub), .init("Local", local)])
    }

    private func load() async {
        loading = true; defer { loading = false }
        path = await PathSnapshot.current()
        locals = Interfaces.addresses()
        gateway = Interfaces.defaultGatewayV4()
        await loadWiFiName()
        async let a = IPInfoService.publicIP(.v4)
        async let b = IPInfoService.publicIP(.v6)
        let (r4, r6) = await (a, b)
        v4 = r4; v6 = r6
        if let r4 { v4 = await IPInfoService.enrich(r4) }
        if let r6 { v6 = await IPInfoService.enrich(r6) }
    }

    private func loadWiFiName() async {
        guard path?.primary == .wifi else { return }
        wifiName = await IPInfoService.wifiName()
        if wifiName == nil && !auth.canAsk {
            wifiNote = auth.authorized ? "iOS doesn't share the Wi-Fi name with this install (it needs the Wi-Fi info permission in the signing profile)." : "Allow location access in Settings › NexUtility to see the Wi-Fi name. Your location is never stored or sent."
        }
    }

    private func loadDemo() {
        path = PathSnapshot(satisfied: true, interfaces: [.wifi], isExpensive: false, isConstrained: false, supportsIPv4: true, supportsIPv6: true, supportsDNS: true, vpnActive: false)
        wifiName = "Home"
        v4 = PublicIPInfo(ip: "203.0.113.42", family: .v4, country: "AT", city: "Vienna", region: "Vienna", org: "A1 Telekom Austria AG", asn: "AS8447", timezone: "Europe/Vienna", colo: nil)
        v6 = PublicIPInfo(ip: "2001:db8:4f2a:1c00::5", family: .v6, country: "AT", city: "Vienna", org: "A1 Telekom Austria AG", asn: "AS8447")
        gateway = IPAddress("192.168.1.1")
        locals = [InterfaceAddress(name: "en0", address: IPAddress("192.168.1.20")!, netmask: IPAddress("255.255.255.0"), isUp: true, isLoopback: false),
                  InterfaceAddress(name: "en0", address: IPAddress("fe80::1c2b:3aff:fe4d:5e6f")!, netmask: IPAddress("ffff:ffff:ffff:ffff::"), isUp: true, isLoopback: false),
                  InterfaceAddress(name: "pdp_ip0", address: IPAddress("10.142.7.19")!, netmask: IPAddress("255.255.255.255"), isUp: true, isLoopback: false)]
    }
}
