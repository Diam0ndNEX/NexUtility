import SwiftUI
import UIKit
import CoreHaptics
import AudioToolbox
import NexCore
import NexUI

/// Device › Haptics and Vibration.
public enum HapticsTestTool {
    public static let id = "device.haptics"
    public static let info = ToolInfo(
        id: id, title: "Haptics and Vibration",
        subtitle: "Taptic Engine taps from light to heavy, system feedback styles, vibration and custom patterns",
        symbol: "iphone.radiowaves.left.and.right", category: .device,
        keywords: ["haptic", "taptic engine", "vibration", "vibrate", "rumble", "feedback", "core haptics", "buzz", "motor"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { HapticsTestView() } }
}

/// Builds Core Haptics events; pure so tests can check timing.
public enum HapticPatterns {
    public struct Event: Equatable, Sendable {
        public var time: Double
        public var duration: Double   // 0 = transient tap
        public var intensity: Float
        public var sharpness: Float
    }

    public static func heartbeat() -> [Event] {
        [0.0, 0.9, 1.8].flatMap { t in
            [Event(time: t, duration: 0, intensity: 1, sharpness: 0.3), Event(time: t + 0.18, duration: 0, intensity: 0.6, sharpness: 0.2)]
        }
    }

    public static func ramp(steps: Int = 10, over seconds: Double = 2) -> [Event] {
        (0..<max(steps, 1)).map { i in
            let x = Float(i + 1) / Float(max(steps, 1))
            return Event(time: Double(i) * seconds / Double(max(steps, 1)), duration: 0, intensity: x, sharpness: 0.5)
        }
    }

    public static func buzz(seconds: Double, intensity: Float, sharpness: Float) -> [Event] {
        [Event(time: 0, duration: seconds, intensity: intensity, sharpness: sharpness)]
    }

    public static func morse(_ text: String) -> [Event] {
        let table: [Character: String] = ["s": "...", "o": "---"]
        var t = 0.0
        var out: [Event] = []
        for ch in text.lowercased() {
            for sym in table[ch] ?? "" {
                let d = sym == "." ? 0.12 : 0.36
                out.append(Event(time: t, duration: d, intensity: 1, sharpness: 0.6))
                t += d + 0.12
            }
            t += 0.24
        }
        return out
    }
}

@MainActor
final class HapticPlayer {
    private var engine: CHHapticEngine?
    let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    func play(_ events: [HapticPatterns.Event]) {
        guard supported else { return }
        do {
            if engine == nil {
                let e = try CHHapticEngine()
                e.isAutoShutdownEnabled = true
                e.resetHandler = { [weak e] in try? e?.start() }
                engine = e
            }
            try engine?.start()
            let hEvents = events.map { ev in
                CHHapticEvent(eventType: ev.duration > 0 ? .hapticContinuous : .hapticTransient,
                              parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: ev.intensity),
                                           CHHapticEventParameter(parameterID: .hapticSharpness, value: ev.sharpness)],
                              relativeTime: ev.time, duration: ev.duration)
            }
            let pattern = try CHHapticPattern(events: hEvents, parameters: [])
            try engine?.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
        } catch {
            NexLog.error("device", "haptics: \(error.localizedDescription)")
        }
    }

    func stop() { engine?.stop() }
}

struct HapticsTestView: View {
    @State private var player = HapticPlayer()
    @State private var intensity = 0.8
    @State private var sharpness = 0.5
    @State private var duration = 0.5
    @State private var played = 0

    var body: some View {
        DevicePage {
            if !player.supported {
                UnavailableNote(title: "No Taptic Engine",
                                reason: UIDevice.current.userInterfaceIdiom == .pad ? "iPad has no Taptic Engine, so there's nothing to test here." : "This device doesn't report haptic hardware.",
                                symbol: "iphone.slash")
            } else {
                DeviceCard("System feedback", symbol: "hand.tap") {
                    TileGrid(minWidth: 96) {
                        feedback("Light") { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                        feedback("Medium") { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                        feedback("Heavy") { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
                        feedback("Soft") { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
                        feedback("Rigid") { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
                        feedback("Selection") { UISelectionFeedbackGenerator().selectionChanged() }
                        feedback("Success") { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                        feedback("Warning") { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
                        feedback("Error") { UINotificationFeedbackGenerator().notificationOccurred(.error) }
                    }
                }
                DeviceCard("Patterns", symbol: "waveform.path.ecg") {
                    TileGrid(minWidth: 120) {
                        feedback("Heartbeat") { player.play(HapticPatterns.heartbeat()) }
                        feedback("Ramp up") { player.play(HapticPatterns.ramp()) }
                        feedback("Long buzz") { player.play(HapticPatterns.buzz(seconds: 1.5, intensity: 1, sharpness: 0.3)) }
                        feedback("SOS") { player.play(HapticPatterns.morse("sos")) }
                    }
                }
                DeviceCard("Custom", symbol: "slider.horizontal.3") {
                    LabeledContent("Intensity") { Slider(value: $intensity, in: 0...1) }
                    LabeledContent("Sharpness") { Slider(value: $sharpness, in: 0...1) }
                    LabeledContent("Length") { Slider(value: $duration, in: 0...3) }
                    Text(duration < 0.05 ? "Single tap" : String(format: "%.1f s buzz", duration)).font(.caption).foregroundStyle(.secondary)
                    Button("Play Custom", systemImage: "play.fill") {
                        played += 1
                        player.play(duration < 0.05
                                    ? [HapticPatterns.Event(time: 0, duration: 0, intensity: Float(intensity), sharpness: Float(sharpness))]
                                    : HapticPatterns.buzz(seconds: duration, intensity: Float(intensity), sharpness: Float(sharpness)))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            DeviceCard("Vibration motor", symbol: "iphone.gen3.radiowaves.left.and.right") {
                Button("Vibrate", systemImage: "waveform") { played += 1; AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
                    .buttonStyle(.bordered)
                Text("The classic system vibration. If haptics feel weak, check Settings › Sounds & Haptics › System Haptics.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .verdictBar(HapticsTestTool.id)
        .onDisappear { player.stop() }
    }

    private func feedback(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button { played += 1; action() } label: {
            Text(title).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }
}
