import SwiftUI
import Combine
import UIKit
import Charts
import NexCore
import NexUI

/// Device › Live System Monitor.
public enum MonitorTool {
    public static let id = "device.monitor"
    public static let info = ToolInfo(
        id: id, title: "Live System Monitor",
        subtitle: "CPU per core, memory, storage, battery, network speed and thermal state, live",
        symbol: "gauge.with.dots.needle.67percent", category: .device,
        keywords: ["cpu", "ram", "memory", "usage", "activity", "monitor", "performance", "network speed",
                   "throughput", "thermal", "temperature", "battery", "storage", "uptime", "dashboard", "system"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { MonitorView() } }
}

enum MonitorMetric: String, CaseIterable, Identifiable {
    case cpu = "CPU", memory = "Memory", network = "Network", battery = "Battery", thermal = "Thermal"
    var id: String { rawValue }
}

enum MonitorWindow: Int, CaseIterable, Identifiable {
    case oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, hour = 3600
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .oneMinute: "1 min"
        case .fiveMinutes: "5 min"
        case .fifteenMinutes: "15 min"
        case .hour: "1 h"
        }
    }
}

struct MonitorView: View {
    @State private var monitor = SystemMonitor.shared
    @State private var metric: MonitorMetric = .cpu
    @State private var window: MonitorWindow = .oneMinute
    @State private var exportURL: URL?
    @State private var error: String?
    @State private var thermal = ProcessInfo.processInfo.thermalState
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var now = Date()

    private var recent: [MonitorSample] { Array(monitor.samples.suffix(window.rawValue)) }
    private var spark: [MonitorSample] { Array(monitor.samples.suffix(60)) }

    var body: some View {
        DevicePage {
            TileGrid { tiles }
            chartCard
            if metric == .cpu, let cores = monitor.latest?.cores, !cores.isEmpty { coresCard(cores) }
            if metric == .memory, let mem = monitor.memory { memoryCard(mem) }
            if metric == .network { networkCard }
            if let error { ErrorText(error) }
            Text("Updates every second while this screen is open. iOS doesn't let apps read temperatures in degrees, charging watts or other apps' usage; the thermal state is the official 4-step reading.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .toolbar {
            ToolbarItemGroup(placement: .secondaryAction) {
                Button(monitor.paused ? "Resume" : "Pause", systemImage: monitor.paused ? "play" : "pause") { monitor.paused.toggle() }
                Button("Export CSV", systemImage: "square.and.arrow.up") { export() }
                    .disabled(monitor.samples.isEmpty)
                Button("Reset Session", systemImage: "arrow.counterclockwise", role: .destructive) { monitor.reset() }
            }
        }
        .sheet(item: Binding(get: { exportURL.map(IdentifiedURL.init) }, set: { exportURL = $0?.url })) { item in
            ShareSheet(items: [item.url])
        }
        .onAppear { monitor.retain() }
        .onDisappear { monitor.release() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermal = ProcessInfo.processInfo.thermalState
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now = $0 }
    }

    // MARK: Tiles

    @ViewBuilder private var tiles: some View {
        let s = monitor.latest
        tileButton(.cpu) {
            StatTile(title: "CPU", symbol: "cpu", value: s.map { percentText($0.cpu) } ?? "…",
                     detail: s.map { "This app \(percentText($0.appCPU))" } ?? "Measuring",
                     tint: .blue, series: spark.map(\.cpu), range: 0...1)
        }
        tileButton(.memory) {
            StatTile(title: "Memory", symbol: "memorychip",
                     value: monitor.memory.map { ByteCount.string($0.used) } ?? "…",
                     detail: monitor.memory.map { "of \(MemoryStats.marketingGB($0.total)) GB · app \(ByteCount.string($0.appFootprint))" } ?? "",
                     tint: .purple, series: spark.map(\.memoryFraction), range: 0...1)
        }
        if let st = monitor.storage {
            StatTile(title: "Storage", symbol: "internaldrive", value: "\(ByteCount.string(st.availableImportant)) free",
                     detail: "\(percentText(st.usedFraction)) used of \(st.marketingSize)", tint: .orange)
        }
        tileButton(.battery) {
            StatTile(title: "Battery", symbol: batterySymbol(s),
                     value: s?.battery.map { percentText($0) } ?? (DeviceCatalog.isSimulator ? "Simulator" : "…"),
                     detail: batteryDetail(s), tint: .green, series: spark.compactMap(\.battery), range: 0...1)
        }
        tileButton(.thermal) {
            StatTile(title: "Thermal", symbol: "thermometer.medium", value: thermal.title,
                     detail: thermal.explanation, tint: thermal.tint)
        }
        tileButton(.network) {
            StatTile(title: "Download", symbol: "arrow.down.circle", value: ByteCount.bitRate(s?.received ?? 0),
                     detail: "Session \(ByteCount.string(monitor.sessionReceived))", tint: .cyan, series: spark.map(\.received))
        }
        tileButton(.network) {
            StatTile(title: "Upload", symbol: "arrow.up.circle", value: ByteCount.bitRate(s?.sent ?? 0),
                     detail: "Session \(ByteCount.string(monitor.sessionSent))", tint: .teal, series: spark.map(\.sent))
        }
        StatTile(title: "Uptime", symbol: "clock.arrow.circlepath", value: DurationText.long(Sysctl.uptime(now: now)),
                 detail: Sysctl.bootTime.map { "Since \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "", tint: .indigo)
    }

    private func tileButton<V: View>(_ m: MonitorMetric, @ViewBuilder _ content: () -> V) -> some View {
        Button { withAnimation(.snappy) { metric = m } } label: {
            content()
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(metric == m ? Color.accentColor : .clear, lineWidth: 2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the \(m.rawValue) graph")
    }

    private func batterySymbol(_ s: MonitorSample?) -> String {
        guard let b = s?.battery else { return "battery.0percent" }
        if s?.charging == true { return "battery.100percent.bolt" }
        switch b {
        case ..<0.13: return "battery.0percent"
        case ..<0.38: return "battery.25percent"
        case ..<0.63: return "battery.50percent"
        case ..<0.88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func batteryDetail(_ s: MonitorSample?) -> String {
        var parts: [String] = []
        if s?.battery == nil { parts.append("Battery level isn't reported here") }
        else if s?.charging == true { parts.append("Charging") }
        else { parts.append("On battery") }
        if lowPower { parts.append("Low Power Mode") }
        return parts.joined(separator: " · ")
    }

    // MARK: Chart

    private var chartCard: some View {
        DeviceCard(metric.rawValue, symbol: "chart.xyaxis.line", trailing: monitor.paused ? "Paused" : nil) {
            Picker("Window", selection: $window) {
                ForEach(MonitorWindow.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Group {
                if recent.count < 2 {
                    ProgressView("Collecting samples…").frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    chart
                }
            }
            .frame(height: 220)
        }
    }

    @ViewBuilder private var chart: some View {
        switch metric {
        case .cpu:
            Chart {
                ForEach(recent, id: \.date) { s in
                    LineMark(x: .value("Time", s.date), y: .value("CPU", s.cpu * 100), series: .value("Series", "All"))
                        .foregroundStyle(by: .value("Series", "All cores"))
                    LineMark(x: .value("Time", s.date), y: .value("CPU", s.appCPU * 100), series: .value("Series", "App"))
                        .foregroundStyle(by: .value("Series", "NexUtility"))
                }
            }
            .chartForegroundStyleScale(["All cores": Color.blue, "NexUtility": Color.orange])
            .chartYScale(domain: 0...100)
            .chartYAxisLabel("%")
        case .memory:
            Chart(recent, id: \.date) { s in
                AreaMark(x: .value("Time", s.date), y: .value("Used", s.memoryFraction * 100))
                    .foregroundStyle(Color.purple.opacity(0.25).gradient)
                LineMark(x: .value("Time", s.date), y: .value("Used", s.memoryFraction * 100))
                    .foregroundStyle(.purple)
            }
            .chartYScale(domain: 0...100)
            .chartYAxisLabel("% used")
        case .network:
            Chart {
                ForEach(recent, id: \.date) { s in
                    LineMark(x: .value("Time", s.date), y: .value("Mbit/s", s.received * 8 / 1_000_000), series: .value("Dir", "Down"))
                        .foregroundStyle(by: .value("Direction", "Download"))
                    LineMark(x: .value("Time", s.date), y: .value("Mbit/s", s.sent * 8 / 1_000_000), series: .value("Dir", "Up"))
                        .foregroundStyle(by: .value("Direction", "Upload"))
                }
            }
            .chartForegroundStyleScale(["Download": Color.cyan, "Upload": Color.teal])
            .chartYAxisLabel("Mbit/s")
        case .battery:
            let points = recent.filter { $0.battery != nil }
            if points.count < 2 {
                UnavailableNote(title: "No battery readings", reason: "iOS reports no battery level in the Simulator. On a device the level updates in 1 % steps.", symbol: "battery.0percent")
            } else {
                Chart(points, id: \.date) { s in
                    LineMark(x: .value("Time", s.date), y: .value("Level", (s.battery ?? 0) * 100))
                        .foregroundStyle(.green)
                }
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("%")
            }
        case .thermal:
            Chart(recent, id: \.date) { s in
                LineMark(x: .value("Time", s.date), y: .value("State", s.thermal))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(.orange)
            }
            .chartYScale(domain: 0...3)
            .chartYAxis {
                AxisMarks(values: [0, 1, 2, 3]) { v in
                    AxisGridLine()
                    AxisValueLabel { Text(["Nominal", "Fair", "Serious", "Critical"][min(max(v.as(Int.self) ?? 0, 0), 3)]) }
                }
            }
        }
    }

    private func coresCard(_ cores: [Double]) -> some View {
        DeviceCard("Per core", symbol: "square.grid.3x3", trailing: "\(cores.count) cores") {
            Chart {
                ForEach(Array(cores.enumerated()), id: \.offset) { i, v in
                    BarMark(x: .value("Core", "\(i + 1)"), y: .value("Use", v * 100))
                        .foregroundStyle(Color.blue.gradient)
                }
            }
            .chartYScale(domain: 0...100)
            .frame(height: 140)
            if let p = Sysctl.int("hw.perflevel0.physicalcpu"), let e = Sysctl.int("hw.perflevel1.physicalcpu") {
                Text("\(p) performance and \(e) efficiency cores. iOS doesn't say which numbered core is which.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func memoryCard(_ m: MemorySnapshot) -> some View {
        DeviceCard("Memory breakdown", symbol: "memorychip") {
            InfoLine("Installed", "\(MemoryStats.marketingGB(m.total)) GB (\(ByteCount.string(m.total)) usable)")
            InfoLine("Active", ByteCount.string(m.active))
            InfoLine("Wired (system)", ByteCount.string(m.wired))
            InfoLine("Compressed", ByteCount.string(m.compressed))
            InfoLine("Inactive (cache)", ByteCount.string(m.inactive))
            InfoLine("Free", ByteCount.string(m.free))
            Divider()
            InfoLine("NexUtility uses", ByteCount.string(m.appFootprint))
            InfoLine("NexUtility may still use", ByteCount.string(m.appAvailable))
        }
    }

    private var networkCard: some View {
        DeviceCard("By connection", symbol: "network") {
            let s = monitor.latest
            InfoLine("Wi-Fi", "↓ \(ByteCount.bitRate(s?.wifi.receivedPerSecond ?? 0))  ↑ \(ByteCount.bitRate(s?.wifi.sentPerSecond ?? 0))")
            InfoLine("Cellular", "↓ \(ByteCount.bitRate(s?.cellular.receivedPerSecond ?? 0))  ↑ \(ByteCount.bitRate(s?.cellular.sentPerSecond ?? 0))")
            InfoLine("Session total", "↓ \(ByteCount.string(monitor.sessionReceived))  ↑ \(ByteCount.string(monitor.sessionSent))")
            InfoLine("Session started", monitor.sessionStart.formatted(date: .omitted, time: .standard))
            Text("All apps together; iOS doesn't show per-app traffic. For data used since boot and IP details, open Network › Data Usage.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func export() {
        do { exportURL = try monitor.exportCSV() } catch { self.error = "Couldn't write the CSV: \(error.localizedDescription)" }
    }
}

struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// UIActivityViewController for files made on demand (ShareLink needs the URL before the tap).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
