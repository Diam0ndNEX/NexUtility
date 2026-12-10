import SwiftUI
import NexCore
import NexUI

public enum PortCheckTool {
    public static let id = "network.port-check"
    public static let info = ToolInfo(
        id: id, title: "Port Check",
        subtitle: "Can this device reach host:port? Checks a list of servers at once (TCP)",
        symbol: "checkmark.circle.badge.questionmark", category: .network,
        keywords: ["port check", "port test", "telnet", "reachability", "tcp connect", "firewall test", "outbound", "is port open"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PortCheckView() } }
}

/// Parses "host:port" lines, "host port", "[v6]:port" and bare hosts (port 443).
enum PortCheckTargets {
    static func parse(_ text: String) -> [(host: String, port: UInt16)] {
        var out: [(host: String, port: UInt16)] = []
        for raw in text.split(whereSeparator: { $0.isNewline || $0 == "," }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                let host = String(line[line.index(after: line.startIndex)..<end])
                let rest = line[line.index(after: end)...].trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                out.append((host, UInt16(rest) ?? 443)); continue
            }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if parts.count == 2, let p = UInt16(parts[1]) { out.append((HostResolver.cleanHost(parts[0]), p)); continue }
            if let url = URL(string: line), let scheme = url.scheme, ["http", "https"].contains(scheme), let h = url.host {
                out.append((h, UInt16(url.port ?? (scheme == "https" ? 443 : 80)))); continue
            }
            if line.filter({ $0 == ":" }).count == 1, let c = line.lastIndex(of: ":"), let p = UInt16(line[line.index(after: c)...]) {
                out.append((String(line[..<c]), p)); continue
            }
            out.append((line, 443))
        }
        return out
    }
}

struct PortCheckView: View {
    struct Row: Identifiable { let id = UUID(); let host: String; let port: UInt16; var result: TCPProbeResult?; var banner: String? }
    @State private var text = "apple.com:443\nsmtp.gmail.com:587\n1.1.1.1:53"
    @State private var timeout = 3.0
    @State private var rows: [Row] = []

    var body: some View {
        ToolScreen(runTitle: "Check", canRun: !PortCheckTargets.parse(text).isEmpty, run: { await run() }) {
            TextField("host:port, one per line", text: $text, axis: .vertical)
                .lineLimit(3...10).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("Tests outgoing connections from this device. Whether a port on your own router is open from the internet can't be tested from inside your network: with CGNAT (shared public IP) it is always closed.")
                .font(.caption).foregroundStyle(.secondary)
        } options: {
            Picker("Timeout", selection: $timeout) { ForEach([1.0, 2, 3, 5, 10], id: \.self) { Text("\(Int($0)) s").tag($0) } }
        } result: {
            if rows.isEmpty { HintText("Green = reachable. Refused = the server answered but nothing listens. Timed out = blocked by a firewall or the server is down.") }
            ForEach(rows) { r in
                HStack(alignment: .top) {
                    Image(systemName: icon(r.result)).foregroundStyle(color(r.result))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(r.host):\(r.port)").font(.callout.monospaced())
                        Text([PortList.service(r.port), r.banner].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Text(label(r.result)).font(.caption.weight(.medium)).foregroundStyle(color(r.result))
                }
            }
            if rows.contains(where: { $0.result != nil }) {
                ReportExportButtons(report: { NetReport(title: "Port check", sections: [.init("Results", rows.map { ("\($0.host):\($0.port)", label($0.result)) })]) })
            }
        }
        .onAppear { if DemoMode.isActive && rows.isEmpty { rows = [Row(host: "apple.com", port: 443, result: .open(ms: 18.2)), Row(host: "smtp.gmail.com", port: 587, result: .open(ms: 24.9), banner: "220 smtp.gmail.com ESMTP"), Row(host: "1.1.1.1", port: 53, result: .open(ms: 9.7)), Row(host: "192.168.1.1", port: 3389, result: .refused(ms: 2.1))] } }
    }

    private func icon(_ r: TCPProbeResult?) -> String {
        switch r { case .open: "checkmark.circle.fill"; case .refused: "xmark.circle.fill"; case .timeout: "clock.badge.xmark"; case .failed: "exclamationmark.triangle.fill"; case nil: "circle.dotted" }
    }
    private func color(_ r: TCPProbeResult?) -> Color {
        switch r { case .open: .green; case .refused: .orange; case .timeout, .failed: .red; case nil: .secondary }
    }
    private func label(_ r: TCPProbeResult?) -> String {
        switch r {
        case .open(let ms): "Open · \(NetFormat.ms(ms))"
        case .refused: "Refused"
        case .timeout: "Timed out"
        case .failed(let m): m
        case nil: "Checking…"
        }
    }

    private func run() async {
        let start = Date()
        rows = PortCheckTargets.parse(text).map { Row(host: $0.host, port: $0.port) }
        let t = timeout
        await withTaskGroup(of: (UUID, TCPProbeResult, String?).self) { g in
            for r in rows {
                g.addTask { let (res, b) = await TCPProbe.connect(host: r.host, port: r.port, timeout: t, banner: true); return (r.id, res, b) }
            }
            for await (id, res, b) in g {
                if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].result = res; rows[i].banner = b }
            }
        }
        let open = rows.filter { $0.result?.isOpen == true }.count
        NetHistory.add(PortCheckTool.id, title: "\(rows.count) targets", summary: "\(open) of \(rows.count) reachable", started: start)
    }
}
