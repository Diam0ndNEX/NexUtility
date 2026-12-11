import SwiftUI
import UIKit
import Charts
import NexCore
import NexUI

/// Device › Battery.
public enum BatteryTool {
    public static let id = "device.battery"
    public static let info = ToolInfo(
        id: id, title: "Battery Monitor",
        subtitle: "Level, charging state and Low Power Mode, with a log of charge speed and drain over time",
        symbol: "battery.75percent", category: .device,
        keywords: ["battery", "charge", "charging speed", "drain", "battery log", "low power mode", "power", "time to full", "usage"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { BatteryView() } }
}

struct BatteryView: View {
    @State private var log = BatteryLogger.shared
    @State private var level = UIDevice.current.batteryLevel
    @State private var state = UIDevice.current.batteryState
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var range = 24
    @State private var confirmClear = false
    @State private var csvURL: URL?

    private var recent: [BatterySample] {
        let since = Date().addingTimeInterval(-Double(range) * 3600)
        return log.samples.filter { $0.date >= since }
    }

    var body: some View {
        let rates = BatteryAnalysis.rates(log.samples, since: Date().addingTimeInterval(-7 * 86_400))
        DevicePage {
            if level < 0 {
                UnavailableNote(title: "No battery reading", reason: DeviceCatalog.isSimulator ? "The Simulator has no battery." : "iOS didn't report a level yet.", symbol: "battery.0percent")
            } else {
                hero
            }
            TileGrid(minWidth: 150) {
                StatTile(title: "Charging speed", symbol: "bolt", value: rates.chargePerMinute.map { String(format: "%.1f %%/min", $0) } ?? "Not enough data",
                         detail: rates.chargePerMinute.flatMap { r in BatteryAnalysis.minutesToFull(level: Double(max(level, 0)), chargePerMinute: r) }
                            .map { state == .charging ? "Full in about \(DurationText.long($0 * 60))" : "From charging sessions this week" } ?? "Logged while the app is open and charging",
                         tint: .green)
                StatTile(title: "Drain", symbol: "battery.25percent", value: rates.drainPerHour.map { String(format: "%.1f %%/h", $0) } ?? "Not enough data",
                         detail: rates.drainPerHour.flatMap { BatteryAnalysis.hoursLeft(level: Double(max(level, 0)), drainPerHour: $0) }
                            .map { "About \(DurationText.long($0 * 3600)) left at this rate" } ?? "Logged while the app is open on battery",
                         tint: .orange)
            }
            DeviceCard("Log", symbol: "chart.xyaxis.line", trailing: "\(log.samples.count) readings") {
                Picker("Range", selection: $range) {
                    Text("6 h").tag(6); Text("24 h").tag(24); Text("3 days").tag(72); Text("7 days").tag(168)
                }
                .pickerStyle(.segmented)
                if recent.count < 2 {
                    Text("The log fills while NexUtility is open: every level change and each time you open the app. Come back later for a graph.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Chart(recent, id: \.date) { s in
                        LineMark(x: .value("Time", s.date), y: .value("Level", s.level * 100))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(.green)
                        if s.charging {
                            PointMark(x: .value("Time", s.date), y: .value("Level", s.level * 100))
                                .symbolSize(12).foregroundStyle(.yellow)
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 200)
                    Label("Yellow dots: charging", systemImage: "circle.fill").font(.caption2).foregroundStyle(.yellow)
                }
                HStack {
                    Button("Export CSV", systemImage: "square.and.arrow.up") { export() }.disabled(log.samples.isEmpty)
                    Spacer()
                    Button("Clear Log", role: .destructive) { confirmClear = true }.disabled(log.samples.isEmpty)
                }
                .buttonStyle(.borderless)
            }
            UnavailableNote(title: "Health, cycles, watts and temperature",
                            reason: "iOS keeps these from apps. For maximum capacity and cycle count, share your Analytics file into Battery Health and Crash Logs. Charging power in watts and temperature in degrees can't be read by any app.",
                            symbol: "lock")
        }
        .confirmationDialog("Delete the whole battery log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) { log.clear() }
        }
        .sheet(item: Binding(get: { csvURL.map(IdentifiedURL.init) }, set: { csvURL = $0?.url })) { ShareSheet(items: [$0.url]) }
        .onAppear { log.install(); log.record(); refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in refresh() }
    }

    private var hero: some View {
        HStack(spacing: 20) {
            Gauge(value: Double(level), in: 0...1) {
                Image(systemName: state == .charging ? "bolt.fill" : "battery.100percent")
            } currentValueLabel: {
                Text("\(Int((level * 100).rounded()))")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(level < 0.2 ? .red : (lowPower ? .yellow : .green))
            .scaleEffect(1.6)
            .frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: 4) {
                Text(stateText).font(.title3.weight(.semibold))
                Text(lowPower ? "Low Power Mode is on" : "Low Power Mode is off").foregroundStyle(lowPower ? .yellow : .secondary)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    private var stateText: String {
        switch state {
        case .charging: "Charging"
        case .full: "Full, plugged in"
        case .unplugged: "On battery"
        default: "Unknown"
        }
    }

    private func refresh() {
        level = UIDevice.current.batteryLevel
        state = UIDevice.current.batteryState
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func export() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NexUtility Battery Log.csv")
        do { try log.csv().write(to: url, atomically: true, encoding: .utf8); csvURL = url } catch {}
    }
}
