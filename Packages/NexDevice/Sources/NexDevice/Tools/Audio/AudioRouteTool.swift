import SwiftUI
import AVFoundation
import NexCore
import NexUI

/// Device › Audio Route.
public enum AudioRouteTool {
    public static let id = "device.audio-route"
    public static let info = ToolInfo(
        id: id, title: "Audio Route",
        subtitle: "Where sound goes and comes from right now: outputs, inputs, sample rate, latency and changes",
        symbol: "airplayaudio", category: .device,
        keywords: ["audio output", "headphones", "airpods", "bluetooth audio", "a2dp", "hfp", "usb audio", "carplay",
                   "airplay", "sample rate", "latency", "buffer", "input", "microphone", "route"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { AudioRouteView() } }
}

enum AudioPortText {
    static func title(_ t: AVAudioSession.Port) -> String {
        switch t {
        case .builtInSpeaker: "Built-in speaker"
        case .builtInReceiver: "Earpiece"
        case .builtInMic: "Built-in microphone"
        case .headphones: "Wired headphones"
        case .headsetMic: "Headset microphone"
        case .bluetoothA2DP: "Bluetooth (A2DP, high quality)"
        case .bluetoothHFP: "Bluetooth (hands-free)"
        case .bluetoothLE: "Bluetooth LE audio"
        case .airPlay: "AirPlay"
        case .HDMI: "HDMI"
        case .lineOut: "Line out"
        case .lineIn: "Line in"
        case .usbAudio: "USB audio"
        case .carAudio: "CarPlay"
        case .virtual: "Virtual"
        case .PCI: "PCI"
        case .fireWire: "FireWire"
        case .displayPort: "DisplayPort"
        case .AVB: "AVB"
        case .thunderbolt: "Thunderbolt"
        default: t.rawValue
        }
    }

    static func reason(_ r: AVAudioSession.RouteChangeReason) -> String {
        switch r {
        case .newDeviceAvailable: "New device connected"
        case .oldDeviceUnavailable: "Device disconnected"
        case .categoryChange: "Audio category changed"
        case .override: "Route overridden"
        case .wakeFromSleep: "Woke from sleep"
        case .noSuitableRouteForCategory: "No suitable route"
        case .routeConfigurationChange: "Configuration changed"
        default: "Changed"
        }
    }
}

struct RouteEvent: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

struct AudioRouteView: View {
    @State private var route = AVAudioSession.sharedInstance().currentRoute
    @State private var events: [RouteEvent] = []
    @State private var tick = 0

    var body: some View {
        let s = AVAudioSession.sharedInstance()
        let _ = tick
        DevicePage {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], spacing: 16) {
                DeviceCard("Output", symbol: "speaker.wave.2") {
                    ForEach(route.outputs, id: \.uid) { port(in: $0) }
                    InfoLine("Volume", percentText(Double(s.outputVolume)))
                    InfoLine("Output latency", ms(s.outputLatency))
                    InfoLine("Channels", "\(s.outputNumberOfChannels)")
                }
                DeviceCard("Input", symbol: "mic") {
                    if route.inputs.isEmpty {
                        Text("No input is active. Inputs show up while an app records.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(route.inputs, id: \.uid) { port(in: $0) }
                    InfoLine("Input available", s.isInputAvailable ? "Yes" : "No")
                    InfoLine("Input latency", ms(s.inputLatency))
                    let inputs = s.availableInputs ?? []
                    if !inputs.isEmpty { InfoLine("Inputs on device", inputs.map(\.portName).joined(separator: ", ")) }
                }
                DeviceCard("Engine", symbol: "gearshape.2") {
                    InfoLine("Sample rate", String(format: "%.0f Hz", s.sampleRate))
                    InfoLine("Buffer", ms(s.ioBufferDuration))
                    InfoLine("Other audio playing", s.isOtherAudioPlaying ? "Yes" : "No")
                    InfoLine("Spatial audio capable", route.outputs.contains { $0.isSpatialAudioEnabled } ? "On" : "Off")
                }
                DeviceCard("Changes while open", symbol: "clock.arrow.2.circlepath") {
                    if events.isEmpty {
                        Text("Plug in headphones or connect AirPods to see changes here.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(events.reversed()) { e in
                        InfoLine(e.date.formatted(date: .omitted, time: .standard), e.text)
                    }
                }
            }
            Text("Classic Bluetooth devices that aren't playing audio don't show up to apps; iOS only exposes the active audio route.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: raw) ?? .unknown
            let now = AVAudioSession.sharedInstance().currentRoute
            let names = now.outputs.map { AudioPortText.title($0.portType) }.joined(separator: ", ")
            events.append(RouteEvent(date: Date(), text: "\(AudioPortText.reason(reason)) → \(names)"))
            route = now
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                route = AVAudioSession.sharedInstance().currentRoute
                tick += 1
            }
        }
    }

    private func port(in p: AVAudioSessionPortDescription) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(p.portName).font(.subheadline.weight(.semibold))
            Text(AudioPortText.title(p.portType) + ((p.channels?.count).map { " · \($0) channel\($0 == 1 ? "" : "s")" } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func ms(_ t: TimeInterval) -> String { String(format: "%.1f ms", t * 1000) }
}
