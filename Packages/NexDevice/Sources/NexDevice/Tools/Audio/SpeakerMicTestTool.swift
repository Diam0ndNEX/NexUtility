import SwiftUI
import AVFoundation
import NexCore
import NexUI

/// Device › Speaker and Microphone Test.
public enum SpeakerMicTestTool {
    public static let id = "device.speakers"
    public static let info = ToolInfo(
        id: id, title: "Speaker and Microphone Test",
        subtitle: "Left and right speaker check, stereo sweep, and record-and-play for each microphone",
        symbol: "speaker.wave.2", category: .device,
        keywords: ["speaker", "stereo", "left right", "earpiece", "microphone", "mic", "record", "playback", "audio test",
                   "front mic", "back mic", "bottom mic", "distortion", "rattle"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SpeakerMicTestView() } }
}

struct MicSource: Identifiable, Hashable {
    let id: String          // "port|dataSourceID"
    let title: String
    let portUID: String
    let dataSourceID: NSNumber?
}

@MainActor
@Observable
final class MicTester: NSObject, AVAudioPlayerDelegate {
    var sources: [MicSource] = []
    var recording: String?
    var playing: String?
    var level: Double = 0          // 0...1
    var peaks: [String: Double] = [:]
    var recorded: Set<String> = []
    var permission: AVAudioApplication.recordPermission = AVAudioApplication.shared.recordPermission
    var error: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    func url(_ source: MicSource) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mic-test-\(abs(source.id.hashValue)).m4a")
    }

    func prepare() async {
        if permission == .undetermined, !DemoMode.isActive {
            _ = await AVAudioApplication.requestRecordPermission()
            permission = AVAudioApplication.shared.recordPermission
        }
        guard permission == .granted else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            self.error = "Couldn't start audio: \(error.localizedDescription)"
        }
        var list: [MicSource] = []
        for port in session.availableInputs ?? [] {
            if let ds = port.dataSources, !ds.isEmpty, port.portType == .builtInMic {
                for d in ds {
                    list.append(MicSource(id: "\(port.uid)|\(d.dataSourceID)", title: "\(d.dataSourceName) microphone", portUID: port.uid, dataSourceID: d.dataSourceID))
                }
            } else {
                list.append(MicSource(id: port.uid, title: port.portName, portUID: port.uid, dataSourceID: nil))
            }
        }
        sources = list
    }

    func record(_ source: MicSource) {
        stopAll()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            if let port = session.availableInputs?.first(where: { $0.uid == source.portUID }) {
                try session.setPreferredInput(port)
                if let id = source.dataSourceID, let ds = port.dataSources?.first(where: { $0.dataSourceID == id }) {
                    try port.setPreferredDataSource(ds)
                }
            }
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                                           AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
            let r = try AVAudioRecorder(url: url(source), settings: settings)
            r.isMeteringEnabled = true
            r.record(forDuration: 4)
            recorder = r
            recording = source.id
            peaks[source.id] = 0
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(60))
                    guard let self, let r = self.recorder else { return }
                    if !r.isRecording { self.finishRecording(source); return }
                    r.updateMeters()
                    let db = Double(r.averagePower(forChannel: 0))
                    self.level = min(max((db + 60) / 60, 0), 1)
                    self.peaks[source.id] = max(self.peaks[source.id] ?? 0, self.level)
                }
            }
        } catch {
            self.error = "Couldn't record: \(error.localizedDescription)"
        }
    }

    private func finishRecording(_ source: MicSource) {
        recorder = nil
        recording = nil
        level = 0
        recorded.insert(source.id)
        play(source)
    }

    func play(_ source: MicSource) {
        meterTask?.cancel()
        player?.stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url(source))
            p.delegate = self
            p.play()
            player = p
            playing = source.id
        } catch {
            self.error = "Couldn't play the recording: \(error.localizedDescription)"
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playing = nil }
    }

    func stopAll() {
        meterTask?.cancel()
        recorder?.stop()
        recorder = nil
        player?.stop()
        player = nil
        recording = nil
        playing = nil
        level = 0
    }

    func cleanUp() {
        stopAll()
        for s in sources { try? FileManager.default.removeItem(at: url(s)) }
    }
}

struct SpeakerMicTestView: View {
    @State private var tone = TonePlayer()
    @State private var speakerPlaying: Channel?
    @State private var sweeping = false
    @State private var mics = MicTester()
    @State private var heard: Set<String> = []

    var body: some View {
        DevicePage {
            DeviceCard("Speakers", symbol: "speaker.wave.2") {
                Text("Each button plays pink noise on one side for 2 seconds. In portrait, iPhone plays left from the earpiece and right from the bottom speaker; they swap when you rotate.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(Channel.allCases) { c in
                        Button { playSide(c) } label: {
                            Label(c.title, systemImage: speakerPlaying == c ? "speaker.wave.3.fill" : "speaker.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(speakerPlaying == c ? .green : nil)
                    }
                }
                Button(sweeping ? "Sweeping…" : "Stereo sweep (20 Hz to 20 kHz, 8 s)", systemImage: "waveform") { sweep() }
                    .disabled(sweeping)
                Text("Listen for rattles, buzzing or a side that's quieter than the other.").font(.caption).foregroundStyle(.secondary)
            }
            DeviceCard("Microphones", symbol: "mic") {
                switch mics.permission {
                case .denied:
                    UnavailableNote(title: "Microphone access is off", reason: "Allow it in Settings › Privacy & Security › Microphone › NexUtility.", symbol: "mic.slash")
                case .undetermined where DemoMode.isActive:
                    Text("Microphone access will be asked when you start.").foregroundStyle(.secondary)
                default:
                    if mics.sources.isEmpty {
                        Text(DeviceCatalog.isSimulator ? "The Simulator has no built-in microphones." : "Looking for microphones…").foregroundStyle(.secondary)
                    }
                    Text("Record 4 seconds while speaking near one microphone; it plays back right after. Each microphone should sound clear.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(mics.sources) { s in micRow(s) }
                }
            }
            if let e = mics.error { ErrorText(e) }
        }
        .verdictBar(SpeakerMicTestTool.id, note: mics.sources.isEmpty ? "" : "\(mics.recorded.count) of \(mics.sources.count) microphones recorded")
        .task { await mics.prepare() }
        .onDisappear { tone.stop(); mics.cleanUp() }
    }

    private func micRow(_ s: MicSource) -> some View {
        HStack(spacing: 12) {
            Image(systemName: mics.recording == s.id ? "mic.fill" : (mics.playing == s.id ? "play.circle.fill" : "mic"))
                .foregroundStyle(mics.recording == s.id ? .red : .accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.title).font(.subheadline.weight(.medium))
                if mics.recording == s.id {
                    ProgressView(value: mics.level).tint(.red)
                } else if let peak = mics.peaks[s.id] {
                    Text(peak < 0.15 ? "Very quiet: blocked or faulty?" : "Peak level \(percentText(peak))")
                        .font(.caption).foregroundStyle(peak < 0.15 ? .orange : .secondary)
                }
            }
            Spacer()
            if mics.recorded.contains(s.id) {
                Button { mics.play(s) } label: { Image(systemName: "play.fill") }.buttonStyle(.bordered)
            }
            Button(mics.recording == s.id ? "Recording" : "Record") { mics.record(s) }
                .buttonStyle(.borderedProminent)
                .disabled(mics.recording != nil)
        }
    }

    private func playSide(_ c: Channel) {
        tone.stop()
        tone.params.waveform = .pinkNoise
        tone.params.amplitude = 0.5
        tone.params.channel = c
        tone.stopSweep()
        try? tone.play()
        speakerPlaying = c
        Task {
            try? await Task.sleep(for: .seconds(2))
            if speakerPlaying == c { tone.stop(); speakerPlaying = nil }
        }
    }

    private func sweep() {
        tone.stop()
        tone.params.waveform = .sine
        tone.params.amplitude = 0.3
        tone.params.channel = .both
        try? tone.play()
        tone.startSweep(from: 20, to: 20_000, duration: 8)
        sweeping = true
        Task {
            try? await Task.sleep(for: .seconds(8))
            tone.stop(); tone.stopSweep(); sweeping = false
        }
    }
}
