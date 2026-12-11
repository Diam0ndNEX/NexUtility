import SwiftUI
import UIKit
import AVKit
import AVFoundation
import CoreMedia
import NexCore
import NexUI

/// Device › Floating Monitors (Picture in Picture).
public enum FloatingMonitorTool {
    public static let id = "device.floating-monitor"
    public static let info = ToolInfo(
        id: id, title: "Floating Monitors",
        subtitle: "Network speed, CPU, memory, battery or a clock in a Picture-in-Picture window over other apps",
        symbol: "pip", category: .device,
        keywords: ["picture in picture", "pip", "floating", "overlay", "network speed meter", "cpu monitor", "fps",
                   "always on top", "clock", "hud", "widget"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { FloatingMonitorView() } }
}

public enum FloatingContent: String, CaseIterable, Identifiable, Sendable {
    case network, cpu, battery, clock, all
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .network: "Network speed"
        case .cpu: "CPU and memory"
        case .battery: "Battery and thermal"
        case .clock: "Clock"
        case .all: "Everything"
        }
    }
    var symbol: String {
        switch self {
        case .network: "arrow.up.arrow.down"
        case .cpu: "cpu"
        case .battery: "battery.75percent"
        case .clock: "clock"
        case .all: "square.grid.2x2"
        }
    }

    /// Lines the floating window shows for a sample. Pure for tests.
    public func lines(_ s: MonitorSample?, now: Date, use24Hour: Bool = true) -> [String] {
        let clock: String = {
            let f = DateFormatter()
            f.dateFormat = use24Hour ? "HH:mm:ss" : "h:mm:ss a"
            return f.string(from: now)
        }()
        guard let s else { return self == .clock ? [clock] : ["Measuring…"] }
        let thermal = ["Nominal", "Fair", "Serious", "Critical"][min(max(s.thermal, 0), 3)]
        let battery = s.battery.map { "\(Int(($0 * 100).rounded())) %\(s.charging ? " ⚡︎" : "")" } ?? "–"
        switch self {
        case .network: return ["↓ " + ByteCount.bitRate(s.received), "↑ " + ByteCount.bitRate(s.sent)]
        case .cpu: return ["CPU " + percentText(s.cpu), "RAM " + percentText(s.memoryFraction)]
        case .battery: return ["Battery " + battery, "Thermal " + thermal]
        case .clock: return [clock]
        case .all: return ["↓ \(ByteCount.bitRate(s.received))  ↑ \(ByteCount.bitRate(s.sent))",
                           "CPU \(percentText(s.cpu))  RAM \(percentText(s.memoryFraction))",
                           "\(battery)  \(thermal)  \(clock)"]
        }
    }
}

/// Draws the monitor text into pixel buffers and feeds them to a sample-buffer layer that PiP shows.
@MainActor
final class FloatingMonitorController: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var pip: AVPictureInPictureController?
    private var timer: Timer?
    var content: FloatingContent = .network
    var onStateChange: ((Bool) -> Void)?
    var lastError: String?
    private let size = CGSize(width: 480, height: 270)

    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func prepare() {
        guard pip == nil, Self.supported else { return }
        displayLayer.videoGravity = .resizeAspect
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let p = AVPictureInPictureController(contentSource: source)
        p.delegate = self
        p.canStartPictureInPictureAutomaticallyFromInline = true
        p.requiresLinearPlayback = true
        pip = p
        SystemMonitor.shared.retain()
        startRendering()
    }

    func toggle() {
        guard let pip else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            lastError = "Couldn't start the audio session PiP needs: \(error.localizedDescription)"
        }
        pip.startPictureInPicture()
    }

    func tearDown() {
        timer?.invalidate()
        timer = nil
        if pip?.isPictureInPictureActive != true {
            SystemMonitor.shared.release()
            pip = nil
        }
    }

    private func startRendering() {
        render()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
    }

    func render() {
        let lines = content.lines(SystemMonitor.shared.latest, now: Date(),
                                  use24Hour: UserDefaults.standard.object(forKey: SettingsKey.use24Hour) as? Bool ?? true)
        guard let buffer = Self.makeSampleBuffer(lines: lines, size: size) else { return }
        if displayLayer.sampleBufferRenderer.status == .failed { displayLayer.sampleBufferRenderer.flush() }
        displayLayer.sampleBufferRenderer.enqueue(buffer)
    }

    static func makeSampleBuffer(lines: [String], size: CGSize) -> CMSampleBuffer? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let fontSize: CGFloat = lines.count >= 3 ? 34 : (lines.count == 2 ? 54 : 84)
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white, .paragraphStyle: para,
            ]
            let text = NSAttributedString(string: lines.joined(separator: "\n"), attributes: attrs)
            let bounds = text.boundingRect(with: size, options: [.usesLineFragmentOrigin], context: nil)
            text.draw(in: CGRect(x: 0, y: (size.height - bounds.height) / 2, width: size.width, height: bounds.height))
        }
        guard let cg = image.cgImage else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                     kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attrs, &pixelBuffer) == kCVReturnSuccess,
              let pb = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.draw(cg, in: CGRect(origin: .zero, size: size))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        var formatDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc)
        guard let formatDesc else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: formatDesc,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: NSMutableDictionary.self)
            dict[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        return sample
    }

    // MARK: AVPictureInPictureSampleBufferPlaybackDelegate (live content: always playing, no seeking)

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in self.onStateChange?(true) }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in self.onStateChange?(false) }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        let text = error.localizedDescription
        Task { @MainActor in
            self.lastError = "Picture in Picture didn't start: \(text)"
            self.onStateChange?(false)
        }
    }
}

/// Hosts the sample-buffer layer in the view tree (PiP needs it attached to a window).
struct SampleLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeUIView(context: Context) -> HostView { HostView(sample: layer) }
    func updateUIView(_ v: HostView, context: Context) {}

    final class HostView: UIView {
        let sample: AVSampleBufferDisplayLayer
        init(sample: AVSampleBufferDisplayLayer) {
            self.sample = sample
            super.init(frame: .zero)
            layer.addSublayer(sample)
            backgroundColor = .black
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            sample.frame = bounds
        }
    }
}

/// One controller for the app: the floating window keeps running after you leave this screen.
@MainActor
enum FloatingMonitorShared {
    static let controller = FloatingMonitorController()
}

struct FloatingMonitorView: View {
    @State private var content: FloatingContent = .network
    @State private var active = false
    @State private var error: String?
    private var controller: FloatingMonitorController { FloatingMonitorShared.controller }

    var body: some View {
        DevicePage {
            if !FloatingMonitorController.supported {
                UnavailableNote(title: "Picture in Picture isn't available",
                                reason: "This device or the Simulator doesn't support Picture in Picture, or it's turned off in Settings › General › Picture in Picture.",
                                symbol: "pip.remove")
            }
            SampleLayerView(layer: controller.displayLayer)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if active { Label("Floating", systemImage: "pip.fill").font(.caption).padding(6).glassEffect(in: .capsule).padding(8) }
                }
            DeviceCard("Show", symbol: "square.grid.2x2") {
                Picker("Show", selection: $content) {
                    ForEach(FloatingContent.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Button {
                controller.toggle()
            } label: {
                Label(active ? "Stop Floating" : "Start Floating", systemImage: active ? "pip.exit" : "pip.enter").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!FloatingMonitorController.supported)
            Text("The window floats over other apps and updates every second. Move it to any corner, pinch to resize, or swipe it to the edge to hide it. It uses some extra battery, and iOS may stop it while another app plays video. Leaving NexUtility with this screen open starts it automatically.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { ErrorText(error) }
        }
        .onAppear {
            controller.content = content
            controller.onStateChange = { on in
                active = on
                error = controller.lastError
            }
            controller.prepare()
            active = controller.pip?.isPictureInPictureActive ?? false
        }
        .onChange(of: content) { controller.content = content; controller.render() }
        .onDisappear { if !active { controller.tearDown() } }
    }
}
