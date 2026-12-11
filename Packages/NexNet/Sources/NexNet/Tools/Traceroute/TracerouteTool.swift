import SwiftUI
import NexCore
import NexUI

public enum TracerouteTool {
    public static let id = "network.traceroute"
    public static let info = ToolInfo(
        id: id, title: "Traceroute",
        subtitle: "Every router on the way to a host, with latency, names and network owners",
        symbol: "point.topleft.down.to.point.bottomright.curvepath", category: .network,
        keywords: ["traceroute", "tracert", "route", "hops", "path", "mtr", "asn", "network owner", "isp"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TracerouteView() } }
}

struct TracerouteView: View {
    @State private var options = TracerouteOptions()
    @State private var hops: [TraceHop] = []
    @State private var target = ""
    @State private var error: String?
    @State private var running = false

    var body: some View {
        ToolScreen(runTitle: "Trace Route", canRun: !options.host.trimmingCharacters(in: .whitespaces).isEmpty, run: { await run() }) {
            HostField(title: "Host", text: $options.host, onSubmit: { Task { await run() } })
        } options: {
            Picker("Probes", selection: $options.probe) { ForEach(TracerouteOptions.Probe.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented)
            Stepper("Max hops: \(options.maxHops)", value: $options.maxHops, in: 1...64)
            Stepper("Probes per hop: \(options.probesPerHop)", value: $options.probesPerHop, in: 1...5)
            Picker("Timeout", selection: $options.timeout) { ForEach([0.5, 1, 1.5, 2, 3], id: \.self) { Text(String(format: "%.1f s", $0)).tag($0) } }
            Toggle("Look Up Host Names", isOn: $options.resolveNames)
            Toggle("Show Network Owner (AS)", isOn: $options.lookupOwners)
            Picker("IP Version", selection: $options.prefer) { ForEach(HostResolver.Preference.allCases) { Text($0.title).tag($0) } }
        } result: {
            if let error { ErrorText(error) }
            if hops.isEmpty && error == nil {
                HintText(running ? "Tracing…" : "Shows each router between you and the host. Hops that don't answer show as *; that's normal for many routers.")
            }
            if !target.isEmpty { Text(target).font(.subheadline.weight(.semibold)) }
            ForEach(hops) { hop in HopRow(hop: hop) }
            if running { ProgressView().frame(maxWidth: .infinity) }
            if !hops.isEmpty && !running {
                if let last = hops.last, !last.reachedTarget {
                    Label("The target didn't answer. It may block traceroute probes; try the other probe type.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ReportExportButtons(report: { report })
            }
        }
        .onAppear { if DemoMode.isActive && hops.isEmpty { loadDemo() } }
    }

    private var report: NetReport {
        NetReport(title: "Traceroute to \(options.host)", sections: [.init("Hops", hops.map { h in
            ("\(h.ttl)", [h.hostname.map { "\($0) (\(h.address?.description ?? "*"))" } ?? h.address?.description ?? "*",
                          h.times.map { $0.map { NetFormat.ms($0) } ?? "*" }.joined(separator: "  "), h.owner ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
        })])
    }

    private func run() async {
        error = nil; hops = []; running = true
        defer { running = false }
        let start = Date()
        NetStores.shared.noteHost(options.host)
        do {
            let ip = try await HostResolver.resolveOne(options.host, prefer: options.prefer)
            target = HostResolver.cleanHost(options.host) == ip.description ? ip.description : "\(HostResolver.cleanHost(options.host)) (\(ip))"
            let result = try await TracerouteEngine.run(target: ip, options: options) { hop in
                Task { @MainActor in
                    if let i = hops.firstIndex(where: { $0.ttl == hop.ttl }) { hops[i] = hop } else { hops.append(hop); hops.sort { $0.ttl < $1.ttl } }
                }
            }
            hops = result
            NetHistory.add(TracerouteTool.id, title: options.host, summary: "\(result.count) hops" + (result.last?.reachedTarget == true ? ", reached" : ", not reached"), started: start, options: options)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadDemo() {
        options.host = "one.one.one.one"
        target = "one.one.one.one (1.1.1.1)"
        let rows: [(String?, String?, [Double?], String?)] = [
            ("192.168.1.1", "router.home", [1.8, 1.4, 1.6], nil),
            ("10.12.0.1", nil, [8.9, 9.4, 8.7], "AS8447 A1 Telekom Austria AG"),
            (nil, nil, [nil, nil, nil], nil),
            ("195.3.70.21", "ae5-0.vie-core1.a1.net", [10.2, 10.6, 10.1], "AS8447 A1 Telekom Austria AG"),
            ("162.158.100.1", nil, [11.0, 11.3, 10.9], "AS13335 CLOUDFLARENET, US"),
            ("1.1.1.1", "one.one.one.one", [10.8, 10.7, 11.1], "AS13335 CLOUDFLARENET, US"),
        ]
        hops = rows.enumerated().map { i, r in
            let ip = r.0.flatMap(IPAddress.init)
            return TraceHop(ttl: i + 1, addresses: r.2.map { $0 == nil ? nil : ip }, times: r.2, hostname: r.1, owner: r.3, reachedTarget: i == rows.count - 1)
        }
    }
}

struct HopRow: View {
    let hop: TraceHop
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(hop.ttl)").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 24, alignment: .trailing)
                .foregroundStyle(hop.reachedTarget ? Color.green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                if let a = hop.address {
                    Text(hop.hostname ?? a.description).font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if hop.hostname != nil { Text(a.description).font(.caption.monospaced()).foregroundStyle(.secondary) }
                } else {
                    Text("* no reply").font(.callout).foregroundStyle(.secondary)
                }
                if let o = hop.owner { Text(o).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let n = hop.note { Text(n).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                ForEach(hop.times.indices, id: \.self) { i in
                    Text(hop.times[i].map { NetFormat.ms($0) } ?? "*").font(.caption.monospacedDigit())
                        .foregroundStyle(hop.times[i] == nil ? Color.secondary : latencyColor(hop.times[i]))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
