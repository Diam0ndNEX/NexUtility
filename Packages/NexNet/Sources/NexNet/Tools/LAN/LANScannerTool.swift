import SwiftUI
import NexCore
import NexUI

public enum LANScannerTool {
    public static let id = "network.lan-scanner"
    public static let info = ToolInfo(
        id: id, title: "LAN Scanner",
        subtitle: "Finds devices on your Wi-Fi: names, services, open ports, new devices since the last scan",
        symbol: "wifi.router", category: .network,
        keywords: ["lan scan", "network scanner", "devices", "who is on my wifi", "ip scanner", "fing", "bonjour", "upnp", "netbios", "local network", "intruder"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LANScannerView() } }
}

struct LANScannerView: View {
    @State private var o = LANScanOptions()
    @State private var devices: [LANDevice] = []
    @State private var progress: Double?
    @State private var status = ""
    @State private var notes: [String] = []
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var selected: LANDevice?
    @State private var stores = NetStores.shared
    @State private var subnetText = ""

    var body: some View {
        ToolScreen(runTitle: "Scan Network", run: { await start() }) {
            if let (ip, sub) = LANScanner.localSubnet() {
                LabeledContent("This device", value: ip.description)
                LabeledContent("Network", value: sub.description)
                if let gw = Interfaces.defaultGatewayV4() { LabeledContent("Router", value: gw.description) }
            } else {
                Label("Not on Wi-Fi. Join a network to scan it.", systemImage: "wifi.slash").foregroundStyle(.secondary)
            }
        } options: {
            TextField("Other subnet, e.g. 192.168.0.0/24", text: $subnetText).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
            Toggle("Ping Sweep (ICMP)", isOn: $o.ping)
            Toggle("Bonjour Services", isOn: $o.bonjour)
            Toggle("UPnP (SSDP)", isOn: $o.ssdp)
            Toggle("Windows Names (NetBIOS)", isOn: $o.netbios)
            Picker("Timeout", selection: $o.timeout) { ForEach([0.5, 1, 1.5, 2], id: \.self) { Text(String(format: "%.1f s", $0)).tag($0) } }
            Text("iOS hides MAC addresses from apps, so devices are told apart by IP, name and services.").font(.caption).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            if let progress {
                ProgressView(value: progress) { Text(status).font(.caption) }
                Button(role: .destructive) { task?.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
            }
            ForEach(notes, id: \.self) { Label($0, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
            if devices.isEmpty && progress == nil && error == nil {
                HintText("Finds phones, computers, TVs, printers and smart home devices. The first scan asks for Local Network permission.")
            }
            if !devices.isEmpty {
                let newCount = devices.filter(\.isNew).count
                HStack {
                    Text("\(devices.count) devices").font(.headline)
                    if newCount > 0 { Text("\(newCount) new").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.orange.opacity(0.25), in: Capsule()) }
                    Spacer()
                }
                ForEach(devices) { d in
                    Button { selected = d } label: { DeviceRow(device: d) }.buttonStyle(.plain)
                }
                HStack {
                    Button { rememberAll() } label: { Label("Mark All as Known", systemImage: "checkmark.circle") }.buttonStyle(.bordered)
                    ReportExportButtons(report: { report }, extraFiles: [("CSV", { try tempFile("LAN devices.csv", csv) })])
                }
            }
        }
        .sheet(item: $selected) { d in NavigationStack { DeviceDetail(device: d) } }
        .onAppear { if DemoMode.isActive && devices.isEmpty { loadDemo() } }
        .onDisappear { task?.cancel() }
    }

    private var csv: String {
        (["ip,name,kind,hostname,services,open_ports,latency_ms"] + devices.map {
            NetFormat.csvLine([$0.ip, $0.displayName, $0.kind.rawValue, $0.hostname ?? "", $0.services.joined(separator: " "),
                               $0.openPorts.map(String.init).joined(separator: " "), $0.latency.map { String(format: "%.1f", $0) } ?? ""])
        }).joined(separator: "\n")
    }

    private var report: NetReport {
        NetReport(title: "LAN scan", sections: [.init("Devices", devices.map { d in
            (d.ip, [d.displayName + " (\(d.kind.rawValue))", d.hostname, d.openPorts.isEmpty ? nil : "Ports: " + d.openPorts.map(String.init).joined(separator: ", "),
                    d.services.isEmpty ? nil : "Services: " + d.services.joined(separator: ", ")].compactMap { $0 }.joined(separator: "\n"))
        })])
    }

    private func rememberAll() {
        for d in devices { stores.knownDevices.upsert(KnownDeviceRecord(ip: d.ip, name: d.displayName)) }
        devices = devices.map { var x = $0; x.isNew = false; return x }
        Haptics.success()
    }

    private func start() async {
        error = nil; notes = []; devices = []; progress = 0; status = "Starting…"
        var opts = o
        opts.subnet = subnetText.trimmingCharacters(in: .whitespaces)
        let known = Set(stores.knownDevices.records.map(\.id))
        let started = Date()
        let t = Task {
            do {
                let found = try await LANScanner.scan(options: opts) { event in
                    Task { @MainActor in
                        switch event {
                        case .progress(let p, let s): progress = p; status = s
                        case .note(let n): notes.append(n)
                        case .device(let d):
                            var d = d
                            d.isNew = !known.isEmpty && !known.contains(d.ip) && !d.isThisDevice
                            if let i = devices.firstIndex(where: { $0.ip == d.ip }) { devices[i] = d } else { devices.append(d) }
                            devices.sort { $0.sortKey < $1.sortKey }
                        }
                    }
                }
                devices = LANScanner.markNew(found, known: known)
                // First scan ever: remember everything so the next one can flag newcomers.
                if known.isEmpty && !DemoMode.isActive { for d in found { stores.knownDevices.upsert(KnownDeviceRecord(ip: d.ip, name: d.displayName)) } }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
        task = t
        await t.value
        progress = nil
        NetHistory.add(LANScannerTool.id, title: opts.subnet.isEmpty ? "Wi-Fi network" : opts.subnet, summary: "\(devices.count) devices, \(devices.filter(\.isNew).count) new", started: started)
    }

    private func loadDemo() {
        func d(_ ip: String, _ name: String?, _ host: String?, services: [String] = [], ports: [UInt16] = [], gw: Bool = false, me: Bool = false, new: Bool = false, ms: Double) -> LANDevice {
            var x = LANDevice(ip: ip)
            if let name { x.bonjourNames = [name] }
            x.hostname = host; x.services = services; x.openPorts = ports; x.isGateway = gw; x.isThisDevice = me; x.isNew = new; x.latency = ms
            return x
        }
        devices = [
            d("192.168.1.1", nil, "router.home", ports: [53, 80, 443], gw: true, ms: 1.9),
            d("192.168.1.12", "Marvi's MacBook Pro", "MacBook-Pro.local", services: ["_companion-link._tcp", "_ssh._tcp"], ports: [22, 445], ms: 4.2),
            d("192.168.1.20", nil, "iPhone.local", ports: [62078], me: true, ms: 0.1),
            d("192.168.1.31", "Living Room TV", nil, services: ["_airplay._tcp"], ports: [7000], ms: 6.8),
            d("192.168.1.40", "HP LaserJet", nil, services: ["_ipp._tcp"], ports: [80, 631, 9100], ms: 5.1),
            d("192.168.1.57", nil, nil, ports: [80], new: true, ms: 12.4),
        ]
    }
}

struct DeviceRow: View {
    let device: LANDevice
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.kind.symbol)
                .font(.title3).frame(width: 34, height: 34)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.displayName).font(.body.weight(.medium)).lineLimit(1)
                    if device.isNew { Text("NEW").font(.caption2.bold()).foregroundStyle(.orange) }
                }
                Text([device.ip, device.kind.rawValue].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let ms = device.latency { Text(NetFormat.ms(ms)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct DeviceDetail: View {
    let device: LANDevice
    @Environment(\.dismiss) private var dismiss
    @State private var ping: LatencyStats?
    @State private var pinging = false
    @State private var ports: [PortResult] = []
    @State private var scanning = false
    @State private var stores = NetStores.shared
    @State private var name = ""
    @State private var mac = ""
    @State private var wakeMessage: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("IP address", value: device.ip)
                if let h = device.hostname { LabeledContent("Host name", value: h) }
                ForEach(device.bonjourNames, id: \.self) { LabeledContent("Bonjour", value: $0) }
                if let u = device.upnp { LabeledContent("UPnP", value: u) }
                if let n = device.netbios { LabeledContent("NetBIOS", value: n) }
                LabeledContent("Kind (guess)", value: device.kind.rawValue)
                if !device.services.isEmpty { LabeledContent("Services", value: device.services.map { $0.replacingOccurrences(of: "._tcp", with: "").replacingOccurrences(of: "_", with: "") }.joined(separator: ", ")) }
                if !device.openPorts.isEmpty { LabeledContent("Open ports", value: device.openPorts.map { "\($0)\(PortList.service($0).map { " \($0)" } ?? "")" }.joined(separator: ", ")) }
            }
            Section("Actions") {
                Button { Task { await doPing() } } label: { Label(pinging ? "Pinging…" : "Ping 10 Times", systemImage: "dot.radiowaves.left.and.right") }.disabled(pinging)
                if let p = ping { Text("Average \(NetFormat.ms(p.avg)), loss \(NetFormat.percent(p.loss, digits: 0)), jitter \(NetFormat.ms(p.jitter))").font(.callout) }
                Button { Task { await scan() } } label: { Label(scanning ? "Scanning…" : "Scan Top 100 Ports", systemImage: "door.left.hand.open") }.disabled(scanning)
                ForEach(ports.filter { $0.state == .open }) { p in Text("\(p.port) \(p.service ?? "")").font(.callout.monospaced()) }
                if device.openPorts.contains(80) || device.openPorts.contains(443) || ports.contains(where: { ($0.port == 80 || $0.port == 443) && $0.state == .open }) {
                    Link(destination: URL(string: "\(device.openPorts.contains(80) ? "http" : "https")://\(device.ip)")!) { Label("Open Web Page", systemImage: "safari") }
                }
                Button { Clipboard.copy(device.ip); Haptics.success() } label: { Label("Copy IP Address", systemImage: "doc.on.doc") }
            }
            Section {
                TextField("Name", text: $name)
                TextField("MAC address (for Wake-on-LAN)", text: $mac).textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("Save as Known Device") {
                    stores.knownDevices.upsert(KnownDeviceRecord(ip: device.ip, name: name.isEmpty ? device.displayName : name, mac: WakeOnLAN.parseMAC(mac).map(WakeOnLAN.formatMAC)))
                    Haptics.success()
                }
                if let m = WakeOnLAN.parseMAC(mac) {
                    Button { do { _ = try WakeOnLAN.send(mac: m, target: device.ip); wakeMessage = "Magic packet sent." } catch { wakeMessage = error.localizedDescription } } label: { Label("Wake Device", systemImage: "power") }
                }
                if let wakeMessage { Text(wakeMessage).font(.caption) }
            } header: { Text("Remember") } footer: { Text("Known devices aren't flagged as new on later scans. iOS can't read MAC addresses, so type it from the device's settings or router.") }
        }
        .navigationTitle(device.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear {
            let known = stores.knownDevices.record(id: device.ip)
            name = known?.name ?? device.displayName
            mac = known?.mac ?? ""
        }
    }

    private func doPing() async {
        pinging = true; defer { pinging = false }
        var o = PingOptions(); o.count = 10; o.interval = 0.3; o.timeout = 1
        guard let probe = try? await PingEngine.factory(device.ip, o) else { return }
        let box = ReplyBox()
        await PingEngine.run(probe: probe, options: o) { box.add($0) }
        ping = LatencyStats(samples: box.all.map(\.ms))
    }

    private func scan() async {
        scanning = true; defer { scanning = false }
        var o = PortScanOptions(); o.timeout = 1; o.grabBanners = false
        ports = await PortScanner.scan(host: device.ip, ports: PortList.top100, options: o) { _, _ in }
    }
}
