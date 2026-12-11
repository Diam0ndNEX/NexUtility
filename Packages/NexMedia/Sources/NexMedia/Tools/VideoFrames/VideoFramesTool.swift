import SwiftUI
import NexCore
import NexUI
import AVFoundation

/// Media › Video Frames: one exact frame or a series as JPEG, PNG or HEIC.
public enum VideoFramesTool {
    public static let id = "media.video-frames"
    public static let info = ToolInfo(
        id: id, title: "Video Frames",
        subtitle: "Save one frame or every N seconds as JPEG, PNG or HEIC",
        symbol: "photo.stack", category: .media,
        keywords: ["frame", "frames", "extract", "still", "image", "snapshot", "thumbnail", "jpeg", "png", "heic", "video to images", "fps"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { VideoFramesView() } }
}

struct VideoFramesView: View {
    @State private var input = MediaInputModel()
    @State private var options = FramesOptions()
    @State private var limitToPart = false
    @State private var partStart: Double = 0
    @State private var partEnd: Double = 0
    @State private var result: MediaBatchResult?
    @State private var error: String?

    private var duration: Double { input.first?.info?.duration ?? 0 }

    var body: some View {
        ToolScreen(runTitle: options.mode == .single ? "Save Frame" : "Save Frames", canRun: input.first?.info != nil, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, multiple: false, emptyHint: "Pick a video.")
            if let thumb = previewTime {
                FramePreview(url: input.first?.url, time: thumb)
                    .frame(maxHeight: 220)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            }
        } options: {
            Picker("Mode", selection: $options.mode) {
                ForEach(FramesMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if duration > 0 {
                switch options.mode {
                case .single:
                    MediaSlider(title: "Time", value: $options.time, range: 0...max(duration, 0.01)) { MediaFormat.duration($0, precise: true) }
                case .every:
                    MediaSlider(title: "Every", value: $options.amount, range: 0.5...60, step: 0.5) { String(format: "%g s", $0) }
                case .perSecond:
                    MediaSlider(title: "Per second", value: $options.amount, range: 1...30, step: 1) { String(format: "%g", $0) }
                }
                if options.mode != .single {
                    Toggle("Only part of the video", isOn: $limitToPart)
                    if limitToPart {
                        MediaSlider(title: "From", value: $partStart, range: 0...max(duration, 0.01)) { MediaFormat.duration($0, precise: true) }
                        MediaSlider(title: "To", value: $partEnd, range: 0...max(duration, 0.01)) { MediaFormat.duration($0, precise: true) }
                    }
                    Text("\(frameCount) image\(frameCount == 1 ? "" : "s")\(frameCount > FramesOperation.limit ? ": too many, at most \(FramesOperation.limit)" : "")")
                        .font(.caption).foregroundStyle(frameCount > FramesOperation.limit ? .red : .secondary)
                }
            }
            Picker("Format", selection: $options.format) {
                ForEach(FrameImageFormat.allCases) { Text($0.title).tag($0) }
            }
            if options.format != .png {
                MediaSlider(title: "Image quality", value: $options.quality, range: 0.3...1) { "\(Int($0 * 100)) %" }
            }
            Picker("Size", selection: $options.maxSide) {
                Text("Full size").tag(0); Text("1920 px").tag(1920); Text("1280 px").tag(1280); Text("640 px").tag(640)
            }
        } result: {
            if let error { ErrorText(error) }
            MediaJobStatus(toolID: VideoFramesTool.id)
            if let result { MediaResultView(result: result) }
        }
        .acceptsFileDrops { input.add(Array($0.prefix(1)), replace: true) }
        .onChange(of: duration) { partEnd = duration; options.time = min(options.time, duration) }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
    }

    private var previewTime: Double? {
        guard input.first?.info != nil else { return nil }
        return options.mode == .single ? options.time : (limitToPart ? partStart : 0)
    }

    private var frameCount: Int {
        var o = options
        o.range = limitToPart ? ClipRange(start: min(partStart, partEnd), end: max(partStart, partEnd)) : nil
        let r = (o.range ?? ClipRange(start: 0, end: duration)).clamped(to: duration)
        return FramesOperation.times(o, range: r, duration: duration).count
    }

    private func run() async {
        guard let url = input.first?.url else { return }
        error = nil; result = nil
        var o = options
        o.range = limitToPart ? ClipRange(start: min(partStart, partEnd), end: max(partStart, partEnd)) : nil
        let (r, e) = await MediaRun.run(FramesOperation(input: url, toolID: VideoFramesTool.id), options: o,
                                        title: "Frames of \(url.lastPathComponent)")
        result = r; error = e
    }
}

/// Shows the exact frame at `time` (updates while the slider moves, throttled by the generator).
struct FramePreview: View {
    let url: URL?
    let time: Double
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.15))
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: "\(url?.path ?? "")-\(Int(time * 10))") {
            guard let url else { return }
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let g = FrameGrabber.generator(for: AVURLAsset(url: url), exact: true, maxSize: CGSize(width: 800, height: 800))
            image = try? await g.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        }
        .accessibilityLabel("Frame at \(MediaFormat.duration(time, precise: true))")
    }
}
