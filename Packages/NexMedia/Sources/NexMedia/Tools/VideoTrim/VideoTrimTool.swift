import SwiftUI
import AVKit
import AVFoundation
import NexCore
import NexUI

/// Media › Video Trimmer: frame-accurate cuts, several kept parts, muted sections, frame grabs, lossless when possible.
public enum VideoTrimTool {
    public static let id = "media.video-trim"
    public static let info = ToolInfo(
        id: id, title: "Video Trimmer",
        subtitle: "Cut to the frame, keep several parts, mute sections, save a frame; lossless when possible",
        symbol: "timeline.selection", category: .media,
        keywords: ["trim", "cut", "clip", "split", "shorten", "video", "frame", "lossless", "segment", "mute", "silence", "section", "still", "screenshot"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { VideoTrimView() } }
}

/// Player state for the trimmer.
@MainActor
@Observable
final class TrimPlayerModel {
    let player = AVPlayer()
    var url: URL?
    var duration: Double = 0
    var current: Double = 0
    var fps: Double = 30
    var isPlaying = false
    var thumbnails: [CGImage] = []
    /// MKV/WebM/AVI: converted for the player first.
    var preparing = false
    var prepareError: String?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var scoped = false

    func load(_ url: URL?) {
        if let old = self.url, scoped { old.stopAccessingSecurityScopedResource() }
        self.url = url
        thumbnails = []; current = 0; duration = 0; isPlaying = false; prepareError = nil
        guard let url else { player.replaceCurrentItem(with: nil); return }
        scoped = url.startAccessingSecurityScopedResource()
        if MediaBridge.forceFFmpeg(url) {
            self.url = nil
            preparing = true
            player.replaceCurrentItem(with: nil)
            Task {
                let dir = NexPaths.jobsTemp.appendingPathComponent("trim-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                do {
                    let readable = try await MediaBridge.readable(url, workspace: dir)
                    preparing = false
                    load(readable)
                } catch {
                    preparing = false
                    prepareError = error.localizedDescription
                }
            }
            return
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.current = t.seconds.isFinite ? t.seconds : 0
                    self.isPlaying = self.player.rate != 0
                }
            }
        }
        Task {
            duration = (try? await asset.load(.duration).seconds) ?? 0
            if let v = try? await asset.loadTracks(withMediaType: .video).first, let f = try? await v.load(.nominalFrameRate), f > 0 { fps = Double(f) }
            await makeThumbnails(asset)
        }
    }

    private func makeThumbnails(_ asset: AVAsset) async {
        guard duration > 0 else { return }
        let g = FrameGrabber.generator(for: asset, exact: false, maxSize: CGSize(width: 160, height: 160))
        let count = 10
        var images: [CGImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let img = try? await g.image(at: t).image { images.append(img) }
        }
        thumbnails = images
    }

    func seek(_ t: Double) {
        let c = min(max(0, t), duration)
        current = c
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    func togglePlay() {
        if player.rate != 0 { player.pause() } else { player.play() }
        isPlaying = player.rate != 0
    }
}

struct VideoTrimView: View {
    @State private var input = MediaInputModel()
    @State private var player = TrimPlayerModel()
    @State private var inPoint: Double = 0
    @State private var outPoint: Double = 0
    @State private var options: VideoOptions = { var o = VideoOptions(); o.copyStreams = true; o.codec = .hevc; o.quality = 0.75; o.suffix = "trimmed"; return o }()
    @State private var frameFormat: FrameImageFormat = .jpeg
    @State private var result: MediaBatchResult?
    @State private var error: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ToolScreen(runTitle: "Save Video", canRun: player.url != nil && keptDuration > 0.05, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, multiple: false, emptyHint: "Pick a video to trim.")
            if player.preparing {
                HStack { ProgressView(); Text("Preparing the video for editing…").foregroundStyle(.secondary) }
            }
            if let e = player.prepareError { ErrorText(e) }
            if player.url != nil { editor }
        } options: {
            Toggle("Fast and lossless", isOn: $options.copyStreams)
            Text(options.copyStreams
                 ? "Copies the picture and sound without re-encoding. Muted sections need re-encoding and turn this off for that save."
                 : "Re-encodes the video; needed for muted sections.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Format", selection: $options.container) {
                ForEach(VideoContainer.allCases) { Text($0.title).tag($0) }
            }
            if !options.copyStreams || !options.edits.muteRanges.isEmpty {
                Picker("Codec", selection: $options.codec) {
                    Text("HEVC").tag(VideoCodec.hevc); Text("H.264").tag(VideoCodec.h264)
                }
                MediaSlider(title: "Quality", value: $options.quality, range: 0...1, format: VideoOptionsForm.qualityText)
            }
            Picker("Frame image", selection: $frameFormat) {
                ForEach(FrameImageFormat.allCases) { Text($0.title).tag($0) }
            }
        } result: {
            if let error { ErrorText(error) }
            if player.url != nil {
                Label("Keeps \(MediaFormat.duration(keptDuration, precise: true))\(segments.count > 1 ? " in \(segments.count) parts" : "")", systemImage: "scissors")
                    .font(.callout.weight(.semibold))
            }
            MediaJobStatus(toolID: VideoTrimTool.id)
            if let result { MediaResultView(result: result, isVideo: result.outputs.first?.pathExtension != frameFormat.fileExtension) }
        }
        .acceptsFileDrops { input.add(Array($0.prefix(1)), replace: true) }
        .onChange(of: input.items.first?.url) { load() }
        .onChange(of: player.duration) { if outPoint == 0 || outPoint > player.duration { outPoint = player.duration } }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
        .onDisappear { player.player.pause() }
    }

    // MARK: Editor

    @ViewBuilder private var editor: some View {
        VideoPlayer(player: player.player)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxHeight: sizeClass == .regular ? 360 : 230)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        TrimTimeline(player: player, inPoint: $inPoint, outPoint: $outPoint, kept: options.edits.segments, muted: options.edits.muteRanges)
            .frame(height: 64)
            .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        HStack {
            Button { player.step(-1) } label: { Image(systemName: "backward.frame.fill") }.accessibilityLabel("Previous frame")
            Spacer()
            Button { player.togglePlay() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .keyboardShortcut(.space, modifiers: [])
            Spacer()
            Text(MediaFormat.duration(player.current, precise: true)).font(.callout.monospacedDigit())
            Spacer()
            Button { player.step(1) } label: { Image(systemName: "forward.frame.fill") }.accessibilityLabel("Next frame")
        }
        .buttonStyle(.borderless)
        HStack {
            Button { inPoint = min(player.current, outPoint) } label: { Label("Start \(MediaFormat.duration(inPoint, precise: true))", systemImage: "arrow.right.to.line") }
                .keyboardShortcut("i", modifiers: [])
            Spacer()
            Button { outPoint = max(player.current, inPoint) } label: { Label("End \(MediaFormat.duration(outPoint, precise: true))", systemImage: "arrow.left.to.line") }
                .keyboardShortcut("o", modifiers: [])
        }
        .buttonStyle(.bordered).font(.callout)
        HStack {
            Button { addKeep() } label: { Label("Keep Part", systemImage: "plus.rectangle.on.rectangle") }
            Spacer()
            Button { addMute() } label: { Label("Mute Part", systemImage: "speaker.slash") }
            Spacer()
            Button { Task { await saveFrame() } } label: { Label("Save Frame", systemImage: "camera") }
        }
        .buttonStyle(.borderless).font(.callout)
        ForEach(options.edits.segments) { r in
            rangeRow(r, symbol: "film", tint: .accentColor, title: "Keep")
        }
        .onDelete { options.edits.segments.remove(atOffsets: $0) }
        ForEach(options.edits.muteRanges) { r in
            rangeRow(r, symbol: "speaker.slash.fill", tint: .red, title: "Mute")
        }
        .onDelete { options.edits.muteRanges.remove(atOffsets: $0) }
        if options.edits.segments.isEmpty {
            Text("Set Start and End, then Save Video. Use Keep Part to keep several parts in one video; they are joined in time order.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rangeRow(_ r: ClipRange, symbol: String, tint: Color, title: String) -> some View {
        Button { player.seek(r.start) } label: {
            Label("\(title) \(MediaFormat.duration(r.start, precise: true)) – \(MediaFormat.duration(r.end, precise: true))", systemImage: symbol)
                .foregroundStyle(tint)
        }
    }

    // MARK: Logic

    private var segments: [ClipRange] {
        options.edits.segments.isEmpty ? [ClipRange(start: inPoint, end: outPoint)] : options.edits.segments
    }
    private var keptDuration: Double { MediaTimeline.normalizedSegments(segments, duration: player.duration).reduce(0) { $0 + $1.duration } }

    private func load() {
        player.load(input.items.first?.url)
        inPoint = 0; outPoint = 0
        options.edits.segments = []; options.edits.muteRanges = []
        result = nil; error = nil
    }

    private func addKeep() {
        guard outPoint - inPoint > 0.05 else { return }
        options.edits.segments.append(ClipRange(start: inPoint, end: outPoint))
        options.edits.segments = MediaTimeline.normalizedSegments(options.edits.segments, duration: player.duration)
        Haptics.tap()
    }

    private func addMute() {
        guard outPoint - inPoint > 0.05 else { return }
        options.edits.muteRanges.append(ClipRange(start: inPoint, end: outPoint))
        Haptics.tap()
    }

    private func run() async {
        guard let url = player.url else { return }
        error = nil; result = nil
        player.player.pause()
        var o = options
        o.edits.segments = segments
        let op = VideoOperation(inputs: [url], toolID: VideoTrimTool.id)
        let (r, e) = await MediaRun.run(op, options: o, title: "Trim \(url.lastPathComponent)")
        result = r; error = e
    }

    private func saveFrame() async {
        guard let url = player.url else { return }
        player.player.pause()
        error = nil
        var o = FramesOptions()
        o.mode = .single
        o.time = player.current
        o.format = frameFormat
        let op = FramesOperation(input: url, toolID: VideoTrimTool.id)
        let (r, e) = await MediaRun.run(op, options: o, title: "Frame of \(url.lastPathComponent)")
        result = r; error = e
    }
}

/// Thumbnail strip with the selection, kept parts, muted parts and the playhead. Drag to scrub.
struct TrimTimeline: View {
    let player: TrimPlayerModel
    @Binding var inPoint: Double
    @Binding var outPoint: Double
    let kept: [ClipRange]
    let muted: [ClipRange]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let d = max(player.duration, 0.001)
            let x: (Double) -> CGFloat = { CGFloat($0 / d) * w }
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(player.thumbnails.enumerated()), id: \.offset) { _, img in
                        Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: w / CGFloat(max(player.thumbnails.count, 1)), height: h).clipped()
                    }
                }
                .frame(width: w, height: h, alignment: .leading)
                .background(Color.secondary.opacity(0.2))
                // Dim outside the selection.
                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, x(inPoint)), height: h)
                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, w - x(outPoint)), height: h).offset(x: x(outPoint))
                ForEach(kept) { r in
                    Rectangle().fill(Color.accentColor.opacity(0.35)).frame(width: max(2, x(r.end) - x(r.start)), height: 8)
                        .offset(x: x(r.start), y: h / 2 - 4)
                }
                ForEach(muted) { r in
                    Rectangle().fill(Color.red.opacity(0.7)).frame(width: max(2, x(r.end) - x(r.start)), height: 6)
                        .offset(x: x(r.start), y: -h / 2 + 3)
                }
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: max(6, x(outPoint) - x(inPoint)), height: h).offset(x: x(inPoint))
                Rectangle().fill(.white).frame(width: 2, height: h + 6).offset(x: x(player.current) - 1).shadow(radius: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                player.player.pause()
                player.seek(Double(min(max(0, v.location.x), w) / w) * d)
            })
            .accessibilityElement()
            .accessibilityLabel("Timeline")
            .accessibilityValue("\(MediaFormat.duration(player.current)) of \(MediaFormat.duration(player.duration))")
            .accessibilityAdjustableAction { dir in
                player.seek(player.current + (dir == .increment ? 1 : -1))
            }
        }
    }
}
