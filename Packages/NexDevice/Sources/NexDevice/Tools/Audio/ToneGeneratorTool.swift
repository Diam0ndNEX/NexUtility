import SwiftUI
import NexCore
import NexUI

/// Device › Tone Generator.
public enum ToneGeneratorTool {
    public static let id = "device.tone-generator"
    public static let info = ToolInfo(
        id: id, title: "Tone Generator",
        subtitle: "Sine, square, triangle, sawtooth and noise from 20 Hz to 20 kHz, with sweeps and left/right",
        symbol: "waveform", category: .device,
        keywords: ["tone", "frequency", "signal generator", "hz", "sine wave", "square wave", "white noise", "pink noise",
                   "sweep", "hearing test", "speaker test", "subwoofer", "440"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ToneGeneratorView() } }
}

/// Maps a 0...1 slider position to 20 Hz...20 kHz on a log scale and back.
public enum LogFrequency {
    public static let range = 20.0...20_000.0
    public static func frequency(_ position: Double) -> Double {
        range.lowerBound * pow(range.upperBound / range.lowerBound, min(max(position, 0), 1))
    }
    public static func position(_ frequency: Double) -> Double {
        let f = min(max(frequency, range.lowerBound), range.upperBound)
        return log(f / range.lowerBound) / log(range.upperBound / range.lowerBound)
    }
}

struct ToneGeneratorView: View {
    @State private var player = TonePlayer()
    @State private var playing = false
    @State private var waveform: Waveform = .sine
    @State private var position = LogFrequency.position(440)
    @State private var volume = 0.3
    @State private var channel: Channel = .both
    @State private var sweeping = false
    @State private var sweepSeconds = 10.0
    @State private var error: String?

    private var frequency: Double { LogFrequency.frequency(position) }

    var body: some View {
        DevicePage {
            VStack(spacing: 4) {
                Text(waveform.isNoise ? waveform.title : format(frequency))
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                Text(waveform.isNoise ? "All frequencies" : noteName(frequency)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            DeviceCard("Frequency", symbol: "slider.horizontal.3") {
                Slider(value: $position, in: 0...1) { Text("Frequency") } minimumValueLabel: { Text("20") } maximumValueLabel: { Text("20k") }
                    .disabled(waveform.isNoise || sweeping)
                HStack {
                    ForEach([50.0, 100, 440, 1_000, 5_000, 10_000, 15_000], id: \.self) { f in
                        Button(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))") { position = LogFrequency.position(f) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                .disabled(waveform.isNoise || sweeping)
                HStack {
                    Button("−1 Hz") { position = LogFrequency.position(frequency - 1) }
                    Button("+1 Hz") { position = LogFrequency.position(frequency + 1) }
                    Spacer()
                    Button("Octave ↓") { position = LogFrequency.position(frequency / 2) }
                    Button("Octave ↑") { position = LogFrequency.position(frequency * 2) }
                }
                .buttonStyle(.borderless)
                .disabled(waveform.isNoise || sweeping)
            }
            DeviceCard("Sound", symbol: "waveform.path") {
                Picker("Waveform", selection: $waveform) { ForEach(Waveform.allCases) { Text($0.title).tag($0) } }
                Picker("Channel", selection: $channel) { ForEach(Channel.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                HStack {
                    Image(systemName: "speaker.fill")
                    Slider(value: $volume, in: 0...1)
                    Image(systemName: "speaker.wave.3.fill")
                }
                Text("Start low. High frequencies at high volume can damage hearing and small speakers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DeviceCard("Sweep", symbol: "arrow.left.and.right") {
                Stepper("Duration \(Int(sweepSeconds)) s", value: $sweepSeconds, in: 5...60, step: 5)
                Button(sweeping ? "Stop Sweep" : "Sweep 20 Hz to 20 kHz", systemImage: sweeping ? "stop.fill" : "arrow.right") { toggleSweep() }
                    .disabled(waveform.isNoise)
                Text("A sweep reveals rattles and dead spots. Most adults hear up to 14 to 17 kHz.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { ErrorText(error) }
        }
        .safeAreaInset(edge: .bottom) {
            Button { toggle() } label: {
                Label(playing ? "Stop" : "Play", systemImage: playing ? "stop.fill" : "play.fill").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.space, modifiers: [])
            .padding(.horizontal).padding(.bottom, 8)
            .background(.bar)
        }
        .onChange(of: position) { player.params.frequency = frequency }
        .onChange(of: waveform) { player.params.waveform = waveform }
        .onChange(of: volume) { player.params.amplitude = Float(volume) }
        .onChange(of: channel) { player.params.channel = channel }
        .onAppear { sync() }
        .onDisappear { player.stop(); playing = false }
    }

    private func sync() {
        player.params.frequency = frequency
        player.params.waveform = waveform
        player.params.amplitude = Float(volume)
        player.params.channel = channel
    }

    private func toggle() {
        if playing {
            player.stop(); playing = false; sweeping = false; player.stopSweep()
        } else {
            sync()
            do { try player.play(); playing = true; error = nil } catch { self.error = "Couldn't start audio: \(error.localizedDescription)" }
        }
    }

    private func toggleSweep() {
        if sweeping {
            player.stopSweep(); sweeping = false
            return
        }
        if !playing { toggle() }
        guard playing else { return }
        player.startSweep(from: 20, to: 20_000, duration: sweepSeconds)
        sweeping = true
        let seconds = sweepSeconds
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if sweeping { player.stopSweep(); sweeping = false }
        }
    }

    private func format(_ f: Double) -> String {
        f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)
    }

    /// Nearest musical note, e.g. "A4 +3 cents".
    private func noteName(_ f: Double) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let n = 12 * log2(f / 440) + 69
        let r = Int(n.rounded())
        let cents = Int(((n - Double(r)) * 100).rounded())
        let name = names[((r % 12) + 12) % 12] + "\(r / 12 - 1)"
        return cents == 0 ? name : "\(name) \(cents > 0 ? "+" : "")\(cents) cents"
    }
}
