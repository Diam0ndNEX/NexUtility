import SwiftUI
import Charts
import NexCore
import NexUI

public enum DNSBenchmarkTool {
    public static let id = "network.dns-benchmark"
    public static let info = ToolInfo(
        id: id, title: "DNS Benchmark",
        subtitle: "Times cached, uncached and random lookups on your DNS and public resolvers, and finds the fastest",
        symbol: "gauge.with.dots.needle.67percent", category: .network,
        keywords: ["dns benchmark", "fastest dns", "dns speed", "namebench", "cloudflare", "google dns", "quad9", "adguard", "opendns", "resolver"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DNSBenchmarkView() } }
}

struct DNSBenchmarkOptions: Codable, Equatable {
    var resolvers: Set<String> = Set(PublicResolver.common.map(\.ip) + ["system"])
    var custom = ""
    var domains = 20
    var useDoH = false
}

struct DNSBenchmarkView: View {
    @State private var o = DNSBenchmarkOptions()
    @State private var results: [DNSBenchmarkResult] = []
    @State private var progress: Double?

    private var servers: [DNSServer] {
        var s: [DNSServer] = o.resolvers.contains("system") ? [.system] : []
        for r in PublicResolver.all where o.resolvers.contains(r.ip) {
            if o.useDoH, let d = r.doh { s.append(.doh(d)) } else { s.append(.udp(r.ip)) }
        }
        for c in o.custom.split(whereSeparator: { $0 == "," || $0 == " " || $0.isNewline }) {
            let t = String(c)
            if t.lowercased().hasPrefix("https://") { s.append(.doh(t)) } else if IPAddress(t) != nil { s.append(.udp(t)) }
        }
        return s
    }

    var body: some View {
        ToolScreen(runTitle: "Run Benchmark", canRun: !servers.isEmpty, run: { await run() }) {
            Text("\(servers.count) resolvers · \(o.domains) popular sites each").font(.subheadline)
            Text("Each site is looked up twice (uncached, then cached), plus random names that no resolver can have cached.").font(.caption).foregroundStyle(.secondary)
        } options: {
            Toggle("System (current DNS)", isOn: binding("system"))
            ForEach(PublicResolver.all) { r in Toggle("\(r.name) · \(r.ip)", isOn: binding(r.ip)) }
            TextField("More: IPs or https:// DoH URLs", text: $o.custom).textInputAutocapitalization(.never).autocorrectionDisabled()
            Toggle("Use DNS over HTTPS where offered", isOn: $o.useDoH)
            Stepper("Sites per resolver: \(o.domains)", value: $o.domains, in: 5...50, step: 5)
        } result: {
            if let progress { ProgressView(value: progress) { Text("Testing… \(Int(progress * 100)) %").font(.caption) } }
            if results.isEmpty && progress == nil { HintText("Finds the quickest DNS server from where you are right now. Results differ between Wi-Fi and cellular.") }
            if let best = results.first, progress == nil {
                Label("Fastest: \(best.name)", systemImage: "trophy.fill").font(.headline).foregroundStyle(.yellow)
                if let sys = results.first(where: { $0.server == .system }), sys.id != best.id, let a = sys.cachedStats.median, let b = best.cachedStats.median {
                    Text("\(String(format: "%.0f", max(0, a - b))) ms faster than your current DNS for cached names.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !results.isEmpty {
                Chart(results) { r in
                    BarMark(x: .value("ms", r.cachedStats.median ?? 0), y: .value("Resolver", r.name))
                        .foregroundStyle(by: .value("Kind", "Cached"))
                    BarMark(x: .value("ms", r.uncachedStats.median ?? 0), y: .value("Resolver", r.name))
                        .foregroundStyle(by: .value("Kind", "Uncached"))
                }
                .chartForegroundStyleScale(["Cached": Color.accentColor, "Uncached": Color.orange])
                .frame(height: CGFloat(max(160, results.count * 34)))
                ForEach(results) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text(r.name).font(.callout.weight(.semibold)); Spacer(); Text(NetFormat.percent(r.reliability, digits: 0) + " answered").font(.caption).foregroundStyle(r.reliability < 0.95 ? .orange : .secondary) }
                        HStack(spacing: 14) {
                            stat("Cached", r.cachedStats.median); stat("Uncached", r.uncachedStats.median); stat("Random", r.randomStats.median)
                        }
                    }
                }
                ReportExportButtons(report: { report })
            }
        }
        .onAppear { if DemoMode.isActive && results.isEmpty { loadDemo() } }
    }

    private func stat(_ label: String, _ v: Double?) -> some View {
        VStack(alignment: .leading) { Text(label).font(.caption2).foregroundStyle(.secondary); Text(NetFormat.ms(v)).font(.caption.monospacedDigit()) }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { o.resolvers.contains(key) }, set: { if $0 { o.resolvers.insert(key) } else { o.resolvers.remove(key) } })
    }

    private var report: NetReport {
        NetReport(title: "DNS benchmark", sections: [.init("Median lookup time (cached / uncached / random)", results.map {
            ($0.name, "\(NetFormat.ms($0.cachedStats.median)) / \(NetFormat.ms($0.uncachedStats.median)) / \(NetFormat.ms($0.randomStats.median)) · \(NetFormat.percent($0.reliability, digits: 0)) answered")
        })])
    }

    private func run() async {
        let start = Date()
        results = []; progress = 0
        let r = await DNSBenchmark.run(servers: servers, domains: o.domains) { p, partial in
            Task { @MainActor in progress = p; results.append(partial) ; results.sort { $0.score < $1.score } }
        }
        results = r; progress = nil
        if let best = r.first { NetHistory.add(DNSBenchmarkTool.id, title: "\(r.count) resolvers", summary: "Fastest: \(best.name), \(NetFormat.ms(best.cachedStats.median)) cached", started: start, options: o) }
    }

    private func loadDemo() {
        func mk(_ s: DNSServer, _ name: String, _ c: Double, _ u: Double, _ r: Double) -> DNSBenchmarkResult {
            DNSBenchmarkResult(server: s, name: name, cached: Array(repeating: c, count: 20), uncached: Array(repeating: u, count: 20), random: Array(repeating: r, count: 5))
        }
        results = [mk(.udp("1.1.1.1"), "Cloudflare", 9.8, 14.2, 21.0), mk(.udp("9.9.9.9"), "Quad9", 11.4, 19.5, 33.0),
                   mk(.udp("8.8.8.8"), "Google", 12.1, 24.8, 30.2), mk(.system, "System", 18.6, 39.0, 47.5), mk(.udp("94.140.14.14"), "AdGuard", 21.3, 44.1, 52.8)]
    }
}
