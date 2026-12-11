import SwiftUI
import UIKit
import Charts
import NexCore
import NexUI

/// Device › Stress Test.
public enum StressTestTool {
    public static let id = "device.stress"
    public static let info = ToolInfo(
        id: id, title: "Stress Test",
        subtitle: "Loads every CPU core and the GPU for minutes and shows when the device throttles",
        symbol: "flame", category: .device,
        keywords: ["stress", "burn in", "throttling", "thermal", "benchmark", "cpu load", "gpu load", "metal", "stability", "heat"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { StressTestView() } }
}

enum StressMode: String, CaseIterable, Identifiable {
    case cpu = "CPU", gpu = "GPU", both = "CPU + GPU"
    var id: String { rawValue }
}

struct StressSample: Identifiable {
    let id = UUID()
    let second: Int
    let cpu: Double
    let gpu: Double
    let thermal: Int
}

struct StressTestView: View {
    @State private var mode: StressMode = .both
    @State private var minutes = 2
    @State private var engine: StressEngine?
    @State private var samples: [StressSample] = []
    @State private var running = false
    @State private var startBattery: Float?
    @State private var endNote = ""

    private var cpuScores: [Double] { samples.map(\.cpu) }
    private var gpuScores: [Double] { samples.map(\.gpu) }

    var body: some View {
        DevicePage {
            DeviceCard("Setup", symbol: "slider.horizontal.3") {
                Picker("Load", selection: $mode) { ForEach(StressMode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .disabled(running)
                Picker("Length", selection: $minutes) {
                    ForEach([1, 2, 5, 10], id: \.self) { Text("\($0) min").tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(running)
                Text("The device gets warm; that's the point. Keep it out of direct sun and off soft surfaces. The test stops by itself if it reaches the critical thermal state.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !samples.isEmpty {
                TileGrid(minWidth: 140) {
                    StatTile(title: "Elapsed", symbol: "timer", value: DurationText.clock(Double(samples.count)), detail: "of \(minutes) min", tint: .indigo)
                    StatTile(title: "Thermal", symbol: "thermometer.medium", value: ProcessInfo.ThermalState(rawValue: samples.last?.thermal ?? 0)?.title ?? "",
                             tint: ProcessInfo.ThermalState(rawValue: samples.last?.thermal ?? 0)?.tint ?? .gray)
                    if mode != .gpu {
                        StatTile(title: "CPU kept", symbol: "cpu", value: ThrottleMath.retained(cpuScores).map { percentText($0) } ?? "…",
                                 detail: "of its starting speed", tint: .blue)
                    }
                    if mode != .cpu {
                        StatTile(title: "GPU kept", symbol: "square.stack.3d.up", value: ThrottleMath.retained(gpuScores).map { percentText($0) } ?? "…",
                                 detail: "of its starting speed", tint: .pink)
                    }
                }
                DeviceCard("Performance over time", symbol: "chart.xyaxis.line") {
                    Chart {
                        ForEach(samples) { s in
                            if mode != .gpu {
                                LineMark(x: .value("Second", s.second), y: .value("%", pct(s.cpu, cpuScores)), series: .value("Unit", "CPU"))
                                    .foregroundStyle(by: .value("Unit", "CPU"))
                            }
                            if mode != .cpu {
                                LineMark(x: .value("Second", s.second), y: .value("%", pct(s.gpu, gpuScores)), series: .value("Unit", "GPU"))
                                    .foregroundStyle(by: .value("Unit", "GPU"))
                            }
                        }
                        RuleMark(y: .value("Start", 100)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(dash: [4]))
                    }
                    .chartForegroundStyleScale(["CPU": Color.blue, "GPU": Color.pink])
                    .chartYScale(domain: 0...130)
                    .chartYAxisLabel("% of start")
                    .chartXAxisLabel("seconds")
                    .frame(height: 220)
                }
            }
            if !endNote.isEmpty {
                Label(endNote, systemImage: "checkmark.circle").font(.callout)
            }
            if let e = engine?.gpuError { ErrorText(e) }
        }
        .safeAreaInset(edge: .bottom) {
            Button { running ? stop(reason: "Stopped.") : start() } label: {
                Label(running ? "Stop" : "Start Stress Test", systemImage: running ? "stop.fill" : "flame.fill")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(running ? .red : .accentColor)
            .controlSize(.large)
            .padding(.horizontal).padding(.bottom, 8)
            .background(.bar)
        }
        .onDisappear { if running { stop(reason: "Stopped when you left the screen.") } }
        .task(id: running) {
            guard running else { return }
            var second = 0
            while running, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard running, let engine else { break }
                second += 1
                let c = engine.takeCounts()
                let thermal = ProcessInfo.processInfo.thermalState
                samples.append(StressSample(second: second, cpu: c.cpu, gpu: c.gpu, thermal: Int(thermal.rawValue)))
                if thermal == .critical { stop(reason: "Stopped: the device reached the critical thermal state."); break }
                if second >= minutes * 60 { stop(reason: "Finished \(minutes) minute\(minutes == 1 ? "" : "s").") }
            }
        }
    }

    private func pct(_ v: Double, _ all: [Double]) -> Double {
        let base = ThrottleMath.baseline(all)
        return base > 0 ? min(v / base * 100, 130) : 0
    }

    private func start() {
        samples = []
        endNote = ""
        UIDevice.current.isBatteryMonitoringEnabled = true
        startBattery = UIDevice.current.batteryLevel >= 0 ? UIDevice.current.batteryLevel : nil
        let e = StressEngine()
        e.start(cpu: mode != .gpu, gpu: mode != .cpu)
        engine = e
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func stop(reason: String) {
        engine?.stop()
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
        var parts = [reason]
        if let r = ThrottleMath.retained(cpuScores), mode != .gpu { parts.append("CPU kept \(percentText(r)) of its speed.") }
        if let r = ThrottleMath.retained(gpuScores), mode != .cpu { parts.append("GPU kept \(percentText(r)).") }
        if let b0 = startBattery, UIDevice.current.batteryLevel >= 0 {
            let used = (b0 - UIDevice.current.batteryLevel) * 100
            if used >= 1 { parts.append(String(format: "Used %.0f %% battery.", used)) }
        }
        endNote = parts.joined(separator: " ")
        Haptics.success()
    }
}
