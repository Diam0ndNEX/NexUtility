import SwiftUI
import NexCore
import NexUI

public enum PortScannerTool {
    public static let id = "network.port-scanner"
    public static let info = ToolInfo(
        id: id, title: "Port Scanner",
        subtitle: "Finds open TCP ports on a host, with service names and banners; export CSV or JSON",
        symbol: "door.left.hand.open", category: .network,
        keywords: ["port scan", "nmap", "open ports", "tcp", "services", "banner", "firewall", "ssh", "http", "smb"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PortScannerView() } }
}

struct PortScannerView: View {
    @State private var o = PortScanOptions()
    @State private var results: [PortResult] = []
    @State private var done = 0
    @State private var total = 0
    @State private var error: String?
    @State private var running = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        ToolScreen(runTitle: "Scan", canRun: !o.host.trimmingCharacters(in: .whitespaces).isEmpty, run: { await start() }) {
            HostField(title: "Host", text: $o.host, prompt: "192.168.1.1 or example.com", onSubmit: { Task { await start() } })
            Picker("Ports", selection: $o.preset) { ForEach(PortScanOptions.Preset.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            if o.preset == .custom {
                TextField("22, 80, 443, 8000-8100", text: $o.custom).font(.body.monospaced()).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
            }
            Text("Scan only devices you own or may test.").font(.caption).foregroundStyle(.secondary)
        } options: {
            Picker("Timeout", selection: $o.timeout) { ForEach([0.5, 1, 1.5, 2, 3, 5], id: \.self) { Text(String(format: "%.1f s", $0)).tag($0) } }
            Stepper("Parallel connections: \(o.concurrency)", value: $o.concurrency, in: 8...200, step: 8)
            Toggle("Read Service Banners", isOn: $o.grabBanners)
            Toggle("Show Closed Ports", isOn: $o.showClosed)
        } result: {
            if let error { ErrorText(error) }
            if running || total > 0 {
                ProgressView(value: Double(done), total: Double(max(1, total))) {
                    Text(running ? "Scanned \(done) of \(total)" : "Scanned \(total) ports").font(.caption)
                }
                if running {
                    Button(role: .destructive) { task?.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
                }
            }
            let open = results.filter { $0.state == .open }
            if total > 0 {
                StatGrid(tiles: [StatTile(label: "Open", value: "\(open.count)", tint: open.isEmpty ? nil : .green),
                                 StatTile(label: "Closed", value: "\(results.filter { $0.state == .closed }.count)"),
                                 StatTile(label: "Filtered", value: "\(results.filter { $0.state == .filtered }.count)")])
            } else if error == nil {
                HintText("Open = a service answers. Closed = the host answered but nothing listens. Filtered = no answer (firewall or host offline).")
            }
            ForEach(results.filter { $0.state == .open || (o.showClosed && $0.state == .closed) }.sorted { $0.port < $1.port }) { r in
                HStack(alignment: .top) {
                    Text("\(r.port)").font(.callout.monospacedDigit().weight(.semibold)).frame(minWidth: 52, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.service ?? "Unknown service").font(.callout)
                        if let b = r.banner { Text(b).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                    }
                    Spacer()
                    Text(r.state.rawValue).font(.caption.weight(.semibold)).foregroundStyle(r.state == .open ? .green : .secondary)
                }
                .contextMenu { if [80, 8080, 8000, 443, 8443, 5000, 5001, 8123, 32400, 9000, 9090].contains(r.port) { Link("Open in Safari", destination: URL(string: "\(r.port == 443 || r.port == 8443 || r.port == 5001 ? "https" : "http")://\(HostResolver.cleanHost(o.host).contains(":") ? "[\(HostResolver.cleanHost(o.host))]" : HostResolver.cleanHost(o.host)):\(r.port)")!) } }
            }
            if !results.isEmpty && !running {
                ReportExportButtons(report: { report }, extraFiles: [
                    ("CSV", { try tempFile("Port scan \(HostResolver.cleanHost(o.host)).csv", PortScanner.csv(results, host: o.host)) }),
                    ("JSON", { try tempFile("Port scan \(HostResolver.cleanHost(o.host)).json", PortScanner.json(results, host: o.host)) }),
                ])
            }
        }
        .onAppear {
            if o.host.isEmpty { o.host = Interfaces.defaultGatewayV4()?.description ?? "" }
            if DemoMode.isActive && results.isEmpty { loadDemo() }
        }
        .onDisappear { task?.cancel() }
    }

    private var report: NetReport {
        NetReport(title: "Port scan: \(o.host)", sections: [
            .init("Summary", [("Ports scanned", "\(total)"), ("Open", "\(results.filter { $0.state == .open }.count)"), ("Preset", o.preset.title)]),
            .init("Open ports", results.filter { $0.state == .open }.map { ("\($0.port)", [$0.service, $0.banner].compactMap { $0 }.joined(separator: " · ")) }),
        ])
    }

    private func start() async {
        error = nil; results = []; done = 0
        let ports: [UInt16]
        do { ports = try o.ports() } catch { self.error = error.localizedDescription; return }
        total = ports.count
        running = true
        let host = HostResolver.cleanHost(o.host)
        NetStores.shared.noteHost(host)
        let started = Date()
        let opts = o
        let t = Task {
            do {
                let ip = try await HostResolver.resolveOne(host)
                let final = await PortScanner.scan(host: ip.description, ports: ports, options: opts) { r, n in
                    Task { @MainActor in
                        done = n
                        results.append(r)
                    }
                }
                results = final
            } catch {
                self.error = error.localizedDescription
            }
        }
        task = t
        await t.value
        running = false
        let open = results.filter { $0.state == .open }
        NetHistory.add(PortScannerTool.id, title: host, summary: "\(open.count) open of \(total): " + open.prefix(12).map { "\($0.port)" }.joined(separator: ", "), started: started, options: o)
    }

    private func loadDemo() {
        o.host = "192.168.1.1"
        total = 100; done = 100
        results = [PortResult(port: 22, state: .open, ms: 3.1, banner: "SSH-2.0-dropbear_2022.83"),
                   PortResult(port: 53, state: .open, ms: 2.4, banner: nil),
                   PortResult(port: 80, state: .open, ms: 2.9, banner: "HTTP/1.1 302 Found · Server: lighttpd"),
                   PortResult(port: 443, state: .open, ms: 3.3, banner: nil),
                   PortResult(port: 445, state: .closed, ms: 2.2, banner: nil),
                   PortResult(port: 1900, state: .open, ms: 2.6, banner: nil)]
    }
}
