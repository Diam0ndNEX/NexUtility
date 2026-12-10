import SwiftUI
import Charts
import AVFoundation
import NexCore
import NexUI

/// Device › Sound Level Meter.
public enum SoundMeterTool {
    public static let id = "device.sound-meter"
    public static let info = ToolInfo(
        id: id, title: "Sound Level Meter",
        subtitle: "Live decibels with min, average, max and a history graph, calibratable",
        symbol: "waveform.badge.mic", category: .device,
        keywords: ["decibel", "db", "dba", "noise", "loudness", "sound level", "spl", "noise meter", "volume meter", "leq"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SoundMeterView() } }
}

/// Running statistics of a measurement. Pure for tests.
public struct SoundStats: Equatable, Sendable {
    public private(set) var minimum = Double.infinity
    public private(set) var maximum = -Double.infinity
    public private(set) var peak = -Double.infinity
    public private(set) var energySum = 0.0
    public private(set) var count = 0
    public init() {}

    public mutating func add(level: Double, peak p: Double) {
        minimum = min(minimum, level)
        maximum = max(maximum, level)
        peak = max(peak, p)
        energySum += pow(10, level / 10)
        count += 1
    }

    /// Energy-average level (Leq).
    public var average: Double { count > 0 ? 10 * log10(energySum / Double(count)) : 0 }
}

@MainActor
@Observable
final class SoundMeter {
    var level: Double = 0          // dB, calibrated
    var stats = SoundStats()
    var history: [(Date, Double)] = []
    var running = false
    var permission = AVAudioApplication.shared.recordPermission
    var error: String?
    var offset: Double = 100
    @ObservationIgnored private let engine = AVAudioEngine()

    func start() async {
        if permission == .undetermined, !DemoMode.isActive {
            _ = await AVAudioApplication.requestRecordPermission()
            permission = AVAudioApplication.shared.recordPermission
        }
        guard permission == .granted, !running else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            // Measurement mode turns off automatic gain, so levels are comparable.
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                error = "No microphone input is available."
                return
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tapBlock { [weak self] rms, peak in
                Task { @MainActor in self?.receive(rms: rms, peak: peak) }
            })
            try engine.start()
            running = true
            error = nil
        } catch {
            self.error = "Couldn't start the microphone: \(error.localizedDescription)"
        }
    }

    nonisolated private static func tapBlock(_ report: @escaping @Sendable (Float, Float) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            let samples = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
            var peak: Float = 0
            for s in samples { peak = max(peak, abs(s)) }
            report(LevelMath.rms(samples), peak)
        }
    }

    private func receive(rms: Float, peak: Float) {
        let db = max(LevelMath.dbfs(rms) + offset, 0)
        let pk = max(LevelMath.dbfs(peak) + offset, 0)
        // Light smoothing so the number is readable.
        level = level == 0 ? db : level * 0.6 + db * 0.4
        stats.add(level: db, peak: pk)
        let now = Date()
        if history.last.map({ now.timeIntervalSince($0.0) >= 0.25 }) ?? true {
            history.append((now, level))
            if history.count > 240 { history.removeFirst(history.count - 240) }
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func reset() {
        stats = SoundStats()
        history.removeAll()
    }
}

struct SoundMeterView: View {
    @State private var meter = SoundMeter()
    @AppStorage("device.soundMeter.calibration") private var calibration = 0.0

    var body: some View {
        DevicePage {
            switch meter.permission {
            case .denied:
                UnavailableNote(title: "Microphone access is off", reason: "Allow it in Settings › Privacy & Security › Microphone › NexUtility.", symbol: "mic.slash")
            default:
                hero
                TileGrid(minWidth: 120) {
                    StatTile(title: "Min", symbol: "arrow.down", value: stat(meter.stats.minimum), tint: .green)
                    StatTile(title: "Average (Leq)", symbol: "equal", value: meter.stats.count > 0 ? String(format: "%.0f dB", meter.stats.average) : "–", tint: .blue)
                    StatTile(title: "Max", symbol: "arrow.up", value: stat(meter.stats.maximum), tint: .orange)
                    StatTile(title: "Peak", symbol: "bolt", value: stat(meter.stats.peak), tint: .red)
                }
                DeviceCard("Last minute", symbol: "chart.xyaxis.line") {
                    Chart {
                        ForEach(Array(meter.history.enumerated()), id: \.offset) { _, p in
                            AreaMark(x: .value("Time", p.0), y: .value("dB", p.1)).foregroundStyle(Color.orange.opacity(0.2).gradient)
                            LineMark(x: .value("Time", p.0), y: .value("dB", p.1)).foregroundStyle(.orange)
                        }
                        RuleMark(y: .value("Risk", 85)).foregroundStyle(.red.opacity(0.5)).lineStyle(StrokeStyle(dash: [4]))
                    }
                    .chartYScale(domain: 20...120)
                    .frame(height: 160)
                }
                DeviceCard("Calibration", symbol: "dial.medium") {
                    Stepper(String(format: "Offset %+.0f dB", calibration), value: $calibration, in: -30...30, step: 1)
                    Text("Phone microphones aren't lab instruments: readings are approximate and unweighted. Compare with a reference meter once and set the offset so both agree.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DeviceCard("Typical levels", symbol: "list.bullet") {
                    ForEach(Self.references, id: \.0) { InfoLine($0.1, "\($0.0) dB") }
                }
            }
            if let e = meter.error { ErrorText(e) }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Reset", systemImage: "arrow.counterclockwise") { meter.reset() }
            }
        }
        .onChange(of: calibration) { meter.offset = 100 + calibration }
        .task {
            meter.offset = 100 + calibration
            await meter.start()
        }
        .onDisappear { meter.stop() }
    }

    static let references: [(Int, String)] = [(30, "Whisper, quiet bedroom"), (45, "Quiet office"), (60, "Normal conversation"),
                                              (70, "Vacuum cleaner"), (85, "Heavy traffic: hearing risk over hours"),
                                              (100, "Concert, power tools"), (120, "Threshold of pain")]

    private func stat(_ v: Double) -> String { v.isFinite ? String(format: "%.0f dB", v) : "–" }

    private var hero: some View {
        let l = meter.level
        let tint: Color = l < 60 ? .green : (l < 85 ? .orange : .red)
        return VStack(spacing: 6) {
            Text(meter.running ? String(format: "%.0f", l) : "–")
                .font(.system(size: 96, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text("dB").font(.title3).foregroundStyle(.secondary)
            Gauge(value: min(max(l, 20), 120), in: 20...120) { EmptyView() }
                .gaugeStyle(.accessoryLinear)
                .tint(Gradient(colors: [.green, .yellow, .orange, .red]))
                .frame(maxWidth: 420)
            if !meter.running, meter.permission == .granted || DeviceCatalog.isSimulator {
                Text(DeviceCatalog.isSimulator ? "The Simulator has no microphone." : "Starting the microphone…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "%.0f decibels", l))
    }
}
