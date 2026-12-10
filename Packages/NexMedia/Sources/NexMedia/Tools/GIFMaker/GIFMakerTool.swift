import SwiftUI
import AVFoundation
import ImageIO
import NexCore
import NexUI

/// Media › GIF Maker.
public enum GIFMakerTool {
    public static let id = "media.gif-maker"
    public static let info = ToolInfo(
        id: id,
        title: "GIF Maker",
        subtitle: "Turn a video clip or photos into a GIF, animated WebP, APNG or MP4; split GIFs into frames",
        symbol: "photo.stack.fill",
        category: .media,
        keywords: ["gif", "animated", "animation", "video to gif", "photos to gif", "boomerang", "loop", "webp", "apng",
                   "caption", "meme", "frames", "split gif", "sticker"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { GIFMakerView() } }
}

struct GIFMakerView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case video = "Video", photos = "Photos", split = "Split"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .video
    @State private var urls: [URL] = []
    @State private var options = GIFOperation.Options()
    @State private var duration: Double = 0
    @State private var output: GIFOperation.Output?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: mode == .split ? "Split into Frames" : "Make \(options.format.title)", canRun: canRun, run: { await run() }) {
            Picker("Source", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            ImagePickerBar(urls: $urls, multiple: mode == .photos, kinds: mode == .video ? [.videos] : [.images]) { output = nil }
            if mode == .photos { ImageStrip(urls: $urls) { output = nil } }
            else if let url = urls.first {
                HStack(spacing: 12) {
                    ThumbnailView(url: url, size: 56)
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text(mode == .video ? String(format: "%.1f s", duration) : "\(ImageIOKit.frameCount(url: url)) frames")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if urls.isEmpty {
                Text(hint).font(.callout).foregroundStyle(.secondary)
            }
        } options: {
            if mode != .split {
                Picker("Format", selection: $options.format) { ForEach(AnimationFormat.allCases) { Text($0.title).tag($0) } }
                if mode == .video {
                    OptionGroup("Clip") {
                        ValueSlider("Start", value: $options.start, in: 0...max(duration, 0.1), step: 0.1) { String(format: "%.1f s", $0) }
                        ValueSlider("End", value: Binding(get: { options.end > 0 ? options.end : duration }, set: { options.end = $0 }),
                                    in: 0...max(duration, 0.1), step: 0.1) { String(format: "%.1f s", $0) }
                        ValueSlider("Speed", value: $options.speed, in: 0.25...4, step: 0.25) { String(format: "%.2g×", $0) }
                        ValueSlider("Frame rate", value: $options.fps, in: 4...30) { "\(Int($0)) fps" }
                        Text(frameEstimate).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    ValueSlider("Each photo", value: $options.photoDuration, in: 0.1...3, step: 0.1) { String(format: "%.1f s", $0) }
                }
                OptionGroup("Size") {
                    Picker("Crop", selection: $options.crop) { ForEach(CropAspectRatio.allCases) { Text($0.title).tag($0) } }
                    ValueSlider("Width", value: Binding(get: { Double(options.width) }, set: { options.width = Int($0) }), in: 120...1080, step: 20) { "\(Int($0)) px" }
                    if options.format == .webp {
                        ValueSlider("Quality", value: $options.quality, in: 0.3...1, step: 0.05) { "\(Int(($0 * 100).rounded()))" }
                    }
                }
                OptionGroup("Playback") {
                    Toggle("Boomerang (play forward then back)", isOn: $options.boomerang)
                    Toggle("Reverse", isOn: $options.reverse)
                    if options.format != .mp4 {
                        Stepper(options.loopCount == 0 ? "Loop forever" : "Play \(options.loopCount + 1) times", value: $options.loopCount, in: 0...20)
                    }
                }
                OptionGroup("Caption") {
                    TextField("Caption text", text: $options.caption)
                    if !options.caption.isEmpty {
                        Toggle("At the top", isOn: $options.captionAtTop)
                        HexColorPicker("Colour", hex: $options.captionColor)
                        Toggle("Outline", isOn: $options.captionOutline)
                        ValueSlider("Size", value: $options.captionSizePercent, in: 4...20, step: 0.5) { String(format: "%.1f%%", $0) }
                    }
                }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: GIFMakerTool.id)
            if let output {
                if mode != .split {
                    if output.result.output.pathExtension == "mp4" {
                        VideoLoopView(url: output.result.output).frame(height: 300)
                    } else {
                        AnimatedImageView(url: output.result.output).frame(height: 300)
                    }
                }
                ImageResultsView([output.result])
                if !output.frameURLs.isEmpty { ShareLink(items: output.frameURLs) { Label("Share All Frames", systemImage: "square.and.arrow.up.on.square") } }
            } else if error == nil {
                Text(mode == .split ? "Every frame is saved as a PNG." : "Tip: MP4 is often 5 to 10 times smaller than a GIF and plays everywhere.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onChange(of: mode) { urls = []; output = nil; error = nil }
        .task(id: urls.first) { await loadDuration() }
        .onAppear { if DemoMode.isActive && urls.isEmpty { mode = .photos; urls = ImageDemo.samples(); options.caption = "Friday" } }
    }

    private var hint: String {
        switch mode {
        case .video: "Pick a video or screen recording, then choose the part to turn into an animation."
        case .photos: "Pick two or more photos; they play in the order shown."
        case .split: "Pick an animated GIF, PNG or WebP to save every frame."
        }
    }

    private var canRun: Bool { mode == .photos ? urls.count >= 2 : !urls.isEmpty }

    private var frameEstimate: String {
        let end = options.end > 0 ? options.end : duration
        let n = max(0, Int(((end - options.start) / (options.speed / options.fps)).rounded(.down)) + 1)
        let frames = min(n, GIFOperation.maxFrames) * (options.boomerang ? 2 : 1)
        return "\(frames) frames, \(String(format: "%.1f", Double(frames) / options.fps)) s" + (n > GIFOperation.maxFrames ? " (limited to \(GIFOperation.maxFrames))" : "")
    }

    private func loadDuration() async {
        guard mode == .video, let url = urls.first else { duration = 0; return }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        duration = d.isFinite ? d : 0
        options.start = 0
        options.end = min(duration, 6)
    }

    private func run() async {
        error = nil; output = nil
        let source: GIFOperation.Source
        switch mode {
        case .video: source = .video(urls[0])
        case .photos: source = .images(urls)
        case .split: source = .split(urls[0])
        }
        do {
            output = try await JobRunner.shared.run(GIFOperation(source: source), options: options,
                                                    title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) photos") {
                JobSummary("\($0.frameCount) frames, \(ByteFormat.string($0.result.outputBytes))", outputs: [$0.result.output])
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Plays an animated GIF / APNG / WebP file.
struct AnimatedImageView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFit
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        load(into: v)
        return v
    }
    func updateUIView(_ v: UIImageView, context: Context) { load(into: v) }

    private func load(into v: UIImageView) {
        guard v.accessibilityIdentifier != url.path else { return }
        v.accessibilityIdentifier = url.path
        guard let src = try? ImageIOKit.source(url) else { return }
        let count = min(CGImageSourceGetCount(src), 300)
        var frames: [UIImage] = []
        var total = 0.0
        for i in 0..<count {
            if let cg = try? ImageIOKit.image(src, index: i, maxPixel: 600) { frames.append(UIImage(cgImage: cg)) }
            total += ImageIOKit.frameDelay(src, index: i)
        }
        v.image = UIImage.animatedImage(with: frames, duration: max(total, 0.1))
        v.startAnimating()
    }
}

/// A muted looping video preview.
struct VideoLoopView: UIViewRepresentable {
    let url: URL
    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
    }
    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        let player = AVQueuePlayer()
        player.isMuted = true
        v.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        player.play()
        return v
    }
    func updateUIView(_ uiView: PlayerView, context: Context) {}
}
