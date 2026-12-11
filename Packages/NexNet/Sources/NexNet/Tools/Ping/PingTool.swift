import SwiftUI
import NexCore
import NexUI

public enum PingTool {
    public static let id = "network.ping"
    public static let info = ToolInfo(
        id: id, title: "Ping",
        subtitle: "ICMP, TCP or HTTP ping with live chart, jitter, packet loss and up to 4 hosts compared",
        symbol: "dot.radiowaves.left.and.right", category: .network,
        keywords: ["ping", "latency", "icmp", "tcp ping", "http ping", "jitter", "packet loss", "rtt", "reachability", "monitor", "uptime"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PingView() } }
}

@MainActor
@Observable
final class PingModel {
    struct HostRun: Identifiable {
        var id: String { host }
        let host: String
        var target = ""
        var replies: [PingReply] = []
        var error: String?
        var stats: LatencyStats { LatencyStats(samples: replies.map(\.ms)) }
        var isDown: Bool { replies.suffix(3).count == 3 && replies.suffix(3).allSatisfy { $0.ms == nil } }
    }
    var runs: [HostRun] = []
    var task: Task<Void, Never>?
    var running: Bool { task != nil }
    var alerts: [String] = []
    var started = Date()

    func start(_ options: PingOptions, alertOnChange: Bool) async {
        stop()
        var seen = Set<String>()
        let hosts = options.hosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard !hosts.isEmpty else { return }
        hosts.forEach { NetStores.shared.noteHost($0) }
        runs = hosts.map { HostRun(host: $0) }
        alerts = []
        started = Date()
        let t = Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                for host in hosts {
                    group.addTask { await self.runOne(host, options, alertOnChange) }
                }
            }
        }
        task = t
        await t.value
        task = nil
        let summary = runs.map { "\($0.host): \(NetFormat.ms($0.stats.avg)), \(NetFormat.percent($0.stats.loss, digits: 0)) loss" }.joined(separator: "; ")
        NetHistory.add(PingTool.id, title: hosts.joined(separator: ", "), summary: summary, started: started, options: options)
    }

    nonisolated private func runOne(_ host: String, _ options: PingOptions, _ alertOnChange: Bool) async {
        do {
            let probe = try await PingEngine.factory(host, options)
            await MainActor.run { self.update(host) { $0.target = probe.targetDescription } }
            await PingEngine.run(probe: probe, options: options) { reply in
                Task { @MainActor in
                    let wasDown = self.runs.first { $0.host == host }?.isDown ?? false
                    self.update(host) { r in
                        r.replies.append(reply)
                        if r.replies.count > 2000 { r.replies.removeFirst(r.replies.count - 2000) }
                    }
                    let nowDown = self.runs.first { $0.host == host }?.isDown ?? false
                    if alertOnChange, wasDown != nowDown {
                        self.alerts.insert("\(Date().formatted(date: .omitted, time: .standard)) \(host) is \(nowDown ? "down" : "back up")", at: 0)
                        nowDown ? Haptics.error() : Haptics.success()
                    }
                }
            }
        } catch {
            await MainActor.run { self.update(host) { $0.error = error.localizedDescription } }
        }
    }

    private func update(_ host: String, _ change: (inout HostRun) -> Void) {
        guard let i = runs.firstIndex(where: { $0.host == host }) else { return }
        change(&runs[i])
    }

    func stop() { task?.cancel() }

    func report(_ o: PingOptions) -> NetReport {
        var sections: [NetReport.Section] = []
        for r in runs {
            let s = r.stats
            var rows: [(String, String)] = [("Target", r.target.isEmpty ? r.host : r.target), ("Method", o.method.title),
                                            ("Sent / received", "\(s.sent) / \(s.received)"), ("Packet loss", NetFormat.percent(s.loss)),
                                            ("Min / avg / max", "\(NetFormat.ms(s.min)) / \(NetFormat.ms(s.avg)) / \(NetFormat.ms(s.max))"),
                                            ("Median", NetFormat.ms(s.median)), ("Jitter", NetFormat.ms(s.jitter)), ("Std deviation", NetFormat.ms(s.stddev))]
            if let e = r.error { rows.append(("Error", e)) }
            rows.append(("Replies", r.replies.map { "#\($0.sequence) " + ($0.ms.map { NetFormat.ms($0) } ?? ($0.note ?? "lost")) }.joined(separator: "\n")))
            sections.append(.init(r.host, rows))
        }
        return NetReport(title: "Ping report", sections: sections)
    }

    func loadDemo() {
        var a = HostRun(host: "1.1.1.1"); a.target = "1.1.1.1"
        var b = HostRun(host: "apple.com"); b.target = "apple.com (17.253.144.10)"
        let base: [Double] = [12.4, 11.8, 13.1, 12.0, 25.6, 12.2, 11.9, 12.7, 14.3, 12.1, 11.7, 12.9, 13.5, 12.0, 12.4, 18.2, 12.3, 12.6, 11.9, 12.2]
        a.replies = base.enumerated().map { PingReply(sequence: $0.offset, ms: $0.offset == 9 ? nil : $0.element, ttl: 58) }
        b.replies = base.enumerated().map { PingReply(sequence: $0.offset, ms: $0.element * 1.9 + Double($0.offset % 3), ttl: 54) }
        runs = [a, b]
    }
}

struct PingView: View {
    @State private var options = PingOptions()
    struct Entry: Identifiable { let id = UUID(); var text: String }
    @State private var entries: [Entry] = [Entry(text: "1.1.1.1")]
    private var hosts: [String] { entries.map(\.text) }
    @State private var continuous = false
    @State private var alertOnChange = true
    @State private var model = PingModel()
    @State private var showLog = false

    var body: some View {
        ToolScreen(runTitle: model.running ? "Pinging…" : "Start Ping", canRun: hosts.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, run: { await start() }) {
            ForEach($entries) { $entry in
                HStack {
                    HostField(title: "Host", text: $entry.text, onSubmit: { Task { await start() } })
                    if entries.count > 1 {
                        Button(role: .destructive) { entries.removeAll { $0.id == entry.id } } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove host")
                    }
                }
            }
            if entries.count < 4 {
                Button { entries.append(Entry(text: "")) } label: { Label("Compare Another Host", systemImage: "plus.circle") }
            }
            Picker("Method", selection: $options.method) {
                ForEach(PingMethod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(options.method.detail).font(.caption).foregroundStyle(.secondary)
        } options: {
            Toggle("Until Stopped", isOn: $continuous)
            if !continuous {
                Stepper("Count: \(options.count)", value: $options.count, in: 1...1000, step: options.count < 10 ? 1 : 10)
            }
            Picker("Interval", selection: $options.interval) {
                ForEach([0.2, 0.5, 1, 2, 5, 10], id: \.self) { Text($0 < 1 ? String(format: "%.1f s", $0) : "\(Int($0)) s").tag($0) }
            }
            Picker("Timeout", selection: $options.timeout) {
                ForEach([0.5, 1, 2, 3, 5], id: \.self) { Text($0 < 1 ? "0.5 s" : "\(Int($0)) s").tag($0) }
            }
            if options.method == .icmp {
                Stepper("Packet size: \(options.payloadSize) bytes", value: $options.payloadSize, in: 0...9000, step: options.payloadSize < 64 ? 8 : 64)
                Stepper("TTL: \(options.ttl)", value: $options.ttl, in: 1...255)
            }
            if options.method == .tcp {
                Stepper("Port: \(options.port)", value: $options.port, in: 1...65535)
                HStack {
                    ForEach([22, 53, 80, 443], id: \.self) { p in Button("\(p)") { options.port = p }.buttonStyle(.bordered).controlSize(.small) }
                }
            }
            if options.method == .http { Toggle("Use HTTPS", isOn: $options.useHTTPS) }
            if options.method != .http {
                Picker("IP Version", selection: $options.prefer) { ForEach(HostResolver.Preference.allCases) { Text($0.title).tag($0) } }
            }
            Toggle("Alert When a Host Goes Down", isOn: $alertOnChange)
        } result: {
            result
        }
        .onAppear { if DemoMode.isActive && model.runs.isEmpty { entries = [Entry(text: "1.1.1.1"), Entry(text: "apple.com")]; model.loadDemo() } }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private var result: some View {
        if model.running {
            Button(role: .destructive) { model.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.red)
                .keyboardShortcut(".", modifiers: .command)
        }
        if model.runs.isEmpty {
            HintText("Enter a host and start. Tip: ICMP is the classic ping; use TCP when a firewall blocks it.")
        } else {
            ForEach(model.alerts, id: \.self) { Label($0, systemImage: "bell.badge").font(.caption) }
            let points = model.runs.flatMap { r in r.replies.suffix(300).map { LatencyPoint(series: r.host, index: $0.sequence, ms: $0.ms) } }
            if !points.isEmpty { LatencyChart(points: points) }
            ForEach(model.runs) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(r.target.isEmpty ? r.host : r.target).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        if r.isDown { Text("DOWN").font(.caption.bold()).foregroundStyle(.red) }
                    }
                    if let e = r.error { ErrorText(e) }
                    let s = r.stats
                    StatGrid(tiles: [
                        StatTile(label: "Average", value: NetFormat.ms(s.avg), tint: latencyColor(s.avg)),
                        StatTile(label: "Min / Max", value: "\(NetFormat.ms(s.min).replacingOccurrences(of: " ms", with: "")) / \(NetFormat.ms(s.max))"),
                        StatTile(label: "Jitter", value: NetFormat.ms(s.jitter)),
                        StatTile(label: "Loss", value: NetFormat.percent(s.loss, digits: s.loss == 0 ? 0 : 1), tint: s.loss == 0 ? .green : s.loss < 0.05 ? .yellow : .red),
                        StatTile(label: "Received", value: "\(s.received)/\(s.sent)"),
                        StatTile(label: "Median", value: NetFormat.ms(s.median)),
                    ])
                }
            }
            DisclosureGroup("Replies", isExpanded: $showLog) {
                ForEach(model.runs) { r in
                    ForEach(r.replies.suffix(100).reversed()) { p in
                        HStack {
                            Text(model.runs.count > 1 ? "\(r.host) #\(p.sequence)" : "#\(p.sequence)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            if let ms = p.ms {
                                Text(NetFormat.ms(ms)).font(.callout.monospacedDigit())
                                if let ttl = p.ttl { Text("TTL \(ttl)").font(.caption2).foregroundStyle(.secondary) }
                            } else {
                                Text(p.note ?? "Lost").font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            ReportExportButtons(report: { model.report(options) })
        }
    }

    private func start() async {
        var o = options
        o.hosts = hosts
        o.count = continuous ? 0 : options.count
        await model.start(o, alertOnChange: alertOnChange)
    }
}
