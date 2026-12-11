import SwiftUI
import Charts
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
#endif

public enum SpeedTestTool {
    public static let id = "network.speed-test"
    public static let info = ToolInfo(
        id: id, title: "Speed Test",
        subtitle: "Download, upload, latency, jitter, loss and lag under load, with history and readiness for games, calls and 4K",
        symbol: "speedometer", category: .network,
        keywords: ["speed test", "speedtest", "internet speed", "bandwidth", "download", "upload", "mbps", "latency", "jitter", "bufferbloat",
                   "responsiveness", "cloudflare", "ndt", "m-lab", "history", "gaming", "streaming", "4k", "video call"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SpeedTestView() } }
}

@MainActor
@Observable
final class SpeedTestModel {
    var phase: SpeedPhase?
    var server = ""
    var live: Double = 0
    var progress: Double = 0
    var downSamples: [(Double, Double)] = []
    var upSamples: [(Double, Double)] = []
    var latencies: [Double] = []
    var result: SpeedTestResult?
    var error: String?
    var task: Task<Void, Never>?
    var running: Bool { task != nil }

    func run(_ o: SpeedTestOptions) async {
        error = nil; result = nil; downSamples = []; upSamples = []; latencies = []; live = 0; server = ""
        let started = Date()
        let t = Task {
            do {
                var r = try await SpeedTestEngine.run(options: o) { e in
                    Task { @MainActor in self.handle(e) }
                }
                r.networkName = await IPInfoService.wifiName()
                r.publicIP = await IPInfoService.publicIP(.v4)?.ip
                self.result = r
                NetStores.shared.speedTests.upsert(SpeedTestRecord(result: r))
                NetHistory.add(SpeedTestTool.id, title: r.server, summary: "↓ \(NetFormat.speed(r.downloadBps)) ↑ \(NetFormat.speed(r.uploadBps)), \(NetFormat.ms(r.idleLatency))", started: started, options: o)
                Haptics.success()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
        task = t
        await t.value
        task = nil
        phase = nil
    }

    private func handle(_ e: SpeedEvent) {
        switch e {
        case .phase(let p): phase = p; progress = 0; live = 0
        case .server(let s): server = s
        case .latency(let ms): latencies.append(ms)
        case .loadedLatency: break
        case .throughput(let p, let bps, let prog):
            live = bps; progress = prog
            if p == .download { downSamples.append((prog, bps)) } else { upSamples.append((prog, bps)) }
        }
    }

    func cancel() { task?.cancel() }
}

struct SpeedTestView: View {
    @State private var o = SpeedTestOptions()
    @State private var model = SpeedTestModel()
    @State private var stores = NetStores.shared
    @State private var filter = "All networks"
    @State private var showConfirmCellular = false
    @State private var watcher = PathWatcher.shared

    var body: some View {
        ToolScreen(runTitle: model.running ? "Testing…" : "Start Test", run: { await start() }) {
            HStack { ConnectionBadge(); Spacer(); if !model.server.isEmpty { Text(model.server).font(.caption).foregroundStyle(.secondary) } }
            gauge
        } options: {
            Picker("Server", selection: $o.provider) { ForEach(SpeedProvider.allCases) { Text($0.title).tag($0) } }
            Picker("Length", selection: $o.length) { ForEach(SpeedTestOptions.Length.allCases) { Text($0.title).tag($0) } }
            Stepper("Parallel streams: \(o.streams)", value: $o.streams, in: 1...16)
            Toggle("Download", isOn: $o.download)
            Toggle("Upload", isOn: $o.upload)
            if watcher.path.isExpensive {
                Label("You're on cellular: a full test can use several hundred MB.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        } result: {
            results
        }
        .confirmationDialog("Run on cellular?", isPresented: $showConfirmCellular, titleVisibility: .visible) {
            Button("Run Test") { Task { await model.run(o) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A fast connection can use \(o.length == .quick ? "100–300" : "300–900") MB of data.") }
        .onAppear { if DemoMode.isActive && model.result == nil { loadDemo() } }
        .onDisappear { model.cancel() }
    }

    private var gauge: some View {
        VStack(spacing: 6) {
            let value = model.running ? model.live : (model.result?.downloadBps ?? 0)
            Text(model.running ? (model.phase?.title ?? "") : (model.result == nil ? "Ready" : "Download"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(NetFormat.mbps(value)).font(.system(size: 54, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText()).animation(.default, value: value)
                Text("Mbps").font(.title3).foregroundStyle(.secondary)
            }
            if model.running {
                ProgressView(value: model.progress)
                Button(role: .destructive) { model.cancel() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.bordered)
            }
            if model.downSamples.count + model.upSamples.count > 2 {
                Chart {
                    ForEach(model.downSamples.indices, id: \.self) { i in
                        LineMark(x: .value("t", model.downSamples[i].0), y: .value("Mbps", model.downSamples[i].1 / 1e6)).foregroundStyle(by: .value("Dir", "Download"))
                    }
                    ForEach(model.upSamples.indices, id: \.self) { i in
                        LineMark(x: .value("t", model.upSamples[i].0), y: .value("Mbps", model.upSamples[i].1 / 1e6)).foregroundStyle(by: .value("Dir", "Upload"))
                    }
                }
                .chartForegroundStyleScale(["Download": Color.accentColor, "Upload": Color.purple])
                .chartXAxis(.hidden)
                .frame(height: 90)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var results: some View {
        if let e = model.error { ErrorText(e) }
        if let r = model.result {
            StatGrid(tiles: [
                StatTile(label: "Download", value: NetFormat.speed(r.downloadBps), tint: .accentColor),
                StatTile(label: "Upload", value: NetFormat.speed(r.uploadBps), tint: .purple),
                StatTile(label: "Latency", value: NetFormat.ms(r.idleLatency), tint: latencyColor(r.idleLatency)),
                StatTile(label: "Jitter", value: NetFormat.ms(r.jitter)),
                StatTile(label: "Packet loss", value: r.packetLoss.map { NetFormat.percent($0, digits: $0 == 0 ? 0 : 1) } ?? "–"),
                StatTile(label: "Under load", value: r.bufferbloatGrade.map { "\($0) · +\(NetFormat.ms(r.bufferbloat))" } ?? "–"),
            ])
            Text("Loaded latency ↓ \(NetFormat.ms(r.loadedLatencyDown))  ↑ \(NetFormat.ms(r.loadedLatencyUp)) · used \(NetFormat.bytes(r.downloadBytes + r.uploadBytes))")
                .font(.caption).foregroundStyle(.secondary)
            ReadinessList(items: Readiness.evaluate(.init(r)))
            ReportExportButtons(report: { report(r) })
        } else if !model.running && model.error == nil {
            HintText("Measures your connection against \(o.provider.title). Close other downloads for an accurate result.")
        }
        history
    }

    @ViewBuilder private var history: some View {
        let all = stores.speedTests.records.map(\.result).sorted { $0.date > $1.date }
        if !all.isEmpty {
            let networks = ["All networks"] + Array(Set(all.map { $0.networkName ?? $0.networkType })).sorted()
            let shown = filter == "All networks" ? all : all.filter { ($0.networkName ?? $0.networkType) == filter }
            Group {
                Text("History").font(.headline).padding(.top, 8)
                Picker("Network", selection: $filter) { ForEach(networks, id: \.self) { Text($0).tag($0) } }
                if shown.count > 1 {
                    Chart(shown.prefix(60), id: \.date) { r in
                        if let d = r.downloadBps { LineMark(x: .value("Date", r.date), y: .value("Mbps", d / 1e6)).foregroundStyle(by: .value("Dir", "Download")).symbol(.circle) }
                        if let u = r.uploadBps { LineMark(x: .value("Date", r.date), y: .value("Mbps", u / 1e6)).foregroundStyle(by: .value("Dir", "Upload")).symbol(.circle) }
                    }
                    .chartForegroundStyleScale(["Download": Color.accentColor, "Upload": Color.purple])
                    .frame(height: 150)
                }
                if let rel = SpeedHistory.reliability(Array(shown.prefix(20))) {
                    LabeledContent("Consistency (last \(min(20, shown.count)) runs)", value: String(format: "%.0f / 100", rel))
                }
                ForEach(shown.prefix(30), id: \.date) { r in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.callout)
                            Text("\(r.networkName ?? r.networkType) · \(r.server)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("↓ \(NetFormat.speed(r.downloadBps))").font(.callout.monospacedDigit())
                            Text("↑ \(NetFormat.speed(r.uploadBps)) · \(NetFormat.ms(r.idleLatency))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            if let rec = stores.speedTests.records.first(where: { $0.result.date == r.date }) { stores.speedTests.delete(id: rec.id) }
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                Button { shareCSV(shown) } label: { Label("Export History as CSV", systemImage: "tablecells") }
            }
        }
    }

    @State private var csvURL: URL?
    private func shareCSV(_ rows: [SpeedTestResult]) {
        csvURL = try? tempFile("Speed tests.csv", SpeedHistory.csv(rows))
        if let csvURL { presentShare(csvURL) }
    }

    private func presentShare(_ url: URL) {
        #if canImport(UIKit)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = top.view
        vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(vc, animated: true)
        #endif
    }

    private func report(_ r: SpeedTestResult) -> NetReport {
        NetReport(title: "Speed test", sections: [
            .init("Result", [("Date", NetFormat.timestamp.string(from: r.date)), ("Server", r.server), ("Network", r.networkName.map { "\(r.networkType) · \($0)" } ?? r.networkType),
                             ("Public IP", r.publicIP ?? "–"), ("Download", NetFormat.speed(r.downloadBps)), ("Upload", NetFormat.speed(r.uploadBps)),
                             ("Latency (idle)", NetFormat.ms(r.idleLatency)), ("Jitter", NetFormat.ms(r.jitter)),
                             ("Latency under load", "↓ \(NetFormat.ms(r.loadedLatencyDown)), ↑ \(NetFormat.ms(r.loadedLatencyUp))"),
                             ("Bufferbloat grade", r.bufferbloatGrade ?? "–"), ("Packet loss", r.packetLoss.map { NetFormat.percent($0) } ?? "not measured"),
                             ("Data used", NetFormat.bytes(r.downloadBytes + r.uploadBytes))]),
            .init("Readiness", Readiness.evaluate(.init(r)).map { ($0.use, "\($0.verdict.rawValue): \($0.reason)") }),
        ])
    }

    private func start() async {
        if watcher.path.isExpensive && watcher.path.primary == .cellular { showConfirmCellular = true; return }
        await model.run(o)
    }

    private func loadDemo() {
        var r = SpeedTestResult()
        r.server = "Cloudflare Vienna (VIE)"; r.downloadBps = 487_300_000; r.uploadBps = 61_800_000
        r.latency = LatencyStats(samples: [9.8, 10.1, 9.6, 10.4, 11.2, 9.9, 10.0, 10.3, 9.7, 10.6])
        r.loadedLatencyDown = 38.2; r.loadedLatencyUp = 52.7; r.packetLoss = 0; r.networkType = "Wi-Fi"; r.networkName = "Home"
        r.downloadBytes = 312_000_000; r.uploadBytes = 41_000_000
        model.result = r
        model.downSamples = (0..<30).map { (Double($0) / 30, 420e6 + Double($0 % 7) * 12e6) }
        model.upSamples = (0..<30).map { (Double($0) / 30, 58e6 + Double($0 % 5) * 1.5e6) }
    }
}

struct ReadinessList: View {
    let items: [Readiness]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ready for").font(.subheadline.weight(.semibold))
            ForEach(items) { i in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: i.symbol).frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(i.use).font(.callout)
                            Spacer()
                            Text(i.verdict.rawValue).font(.caption.weight(.bold))
                                .foregroundStyle(i.verdict == .pass ? .green : i.verdict == .borderline ? .yellow : i.verdict == .fail ? .red : .secondary)
                        }
                        if i.verdict != .pass { Text(i.reason).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
    }
}
