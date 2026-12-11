import SwiftUI
import AVFoundation
import NexCore
import NexUI

/// Device › Volume Button Test.
public enum ButtonTestTool {
    public static let id = "device.buttons"
    public static let info = ToolInfo(
        id: id, title: "Volume Button Test",
        subtitle: "Detects every press of volume up and volume down",
        symbol: "plusminus", category: .device,
        keywords: ["buttons", "volume up", "volume down", "hardware buttons", "keys", "side button", "action button"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ButtonTestView() } }
}

/// Turns volume readings into button presses. Pure for tests.
public struct VolumePressDetector: Equatable, Sendable {
    public private(set) var ups = 0
    public private(set) var downs = 0
    private var last: Float?
    public init(initial: Float? = nil) { last = initial }

    public enum Press: Equatable, Sendable { case up, down }

    /// Feeds a new volume (0...1). Returns the press it implies, if any.
    public mutating func feed(_ volume: Float) -> Press? {
        defer { last = volume }
        guard let last, abs(volume - last) > 0.001 else { return nil }
        if volume > last { ups += 1; return .up }
        downs += 1
        return .down
    }
}

@MainActor
@Observable
final class VolumeWatcher {
    var detector = VolumePressDetector()
    var volume: Float = 0
    var lastPress: VolumePressDetector.Press?
    var pressCount = 0
    var error: String?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    func start() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            self.error = "Couldn't start audio: \(error.localizedDescription)"
        }
        volume = session.outputVolume
        detector = VolumePressDetector(initial: volume)
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] s, _ in
            let v = s.outputVolume
            Task { @MainActor in
                guard let self else { return }
                self.volume = v
                if let p = self.detector.feed(v) {
                    self.lastPress = p
                    self.pressCount += 1
                    Haptics.tap()
                }
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct ButtonTestView: View {
    @State private var watcher = VolumeWatcher()

    var body: some View {
        DevicePage {
            HStack(spacing: 16) {
                key("Volume up", "plus", count: watcher.detector.ups, lit: watcher.lastPress == .up)
                key("Volume down", "minus", count: watcher.detector.downs, lit: watcher.lastPress == .down)
            }
            .id(watcher.pressCount)
            DeviceCard("Volume", symbol: "speaker.wave.2") {
                ProgressView(value: Double(watcher.volume)).tint(.accentColor)
                Text(percentText(Double(watcher.volume))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if watcher.volume >= 0.999 || watcher.volume <= 0.001 {
                Label(watcher.volume >= 0.999 ? "Volume is at maximum, so Volume up can't register. Press Volume down first." :
                        "Volume is at zero, so Volume down can't register. Press Volume up first.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let e = watcher.error { ErrorText(e) }
            UnavailableNote(title: "Side, Action and Camera Control buttons",
                            reason: "iOS doesn't tell apps when these are pressed, so no app can test them. Check them by using them: lock the screen, run the Action button's action, open the camera.",
                            symbol: "info.circle")
        }
        .verdictBar(ButtonTestTool.id, note: "Up \(watcher.detector.ups)×, down \(watcher.detector.downs)×")
        .onAppear { watcher.start() }
        .onDisappear { watcher.stop() }
    }

    private func key(_ title: String, _ symbol: String, count: Int, lit: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .bold))
                .frame(width: 88, height: 88)
                .background((lit ? Color.green : Color.secondary.opacity(0.2)).gradient, in: Circle())
                .foregroundStyle(lit ? .white : .primary)
                .scaleEffect(lit ? 1.06 : 1)
                .animation(.spring(duration: 0.25), value: lit)
            Text(title).font(.headline)
            Text(count == 0 ? "Not pressed yet" : "Pressed \(count)×").font(.caption).foregroundStyle(count > 0 ? .green : .secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
