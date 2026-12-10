import SwiftUI
import NexCore
import NexUI

/// Media › Video Compressor: smaller videos by quality, bitrate or exact target size, in a batch.
public enum VideoCompressTool {
    public static let id = "media.video-compress"
    public static let info = ToolInfo(
        id: id, title: "Video Compressor",
        subtitle: "Shrink videos to a quality, bitrate or exact size, many at once",
        symbol: "film.stack", category: .media,
        keywords: ["compress", "video", "shrink", "smaller", "reduce", "size", "mb", "discord", "whatsapp", "email", "hevc", "h265", "h264", "mp4", "mov", "batch"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { VideoCompressView() } }
}

struct VideoCompressView: View {
    @State private var input = MediaInputModel()
    @State private var options = VideoOptions.preset(.whatsapp)
    @State private var result: MediaBatchResult?
    @State private var error: String?
    @State private var showAdvanced = false

    var body: some View {
        ToolScreen(runTitle: input.items.count > 1 ? "Compress \(input.items.count) Videos" : "Compress", canRun: !input.urls.isEmpty, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, emptyHint: "Pick one or more videos. They are compressed one after another and saved to NexUtility Output › Video.")
        } options: {
            MediaPresetMenu(toolID: VideoCompressTool.id, options: $options, builtins: VideoPreset.allCases,
                            title: \.title, symbol: \.symbol, make: VideoOptions.preset)
            VideoOptionsForm(options: $options, sections: [.size], sourceIsHDR: input.first?.info?.isHDR ?? false)
            Picker("Resolution", selection: $options.resolution) {
                ForEach(VideoResolution.allCases.filter { $0 != .custom }) { Text($0.title).tag($0) }
            }
            Picker("Codec", selection: $options.codec) {
                Text("HEVC (smaller)").tag(VideoCodec.hevc)
                Text("H.264 (plays everywhere)").tag(VideoCodec.h264)
            }
            DisclosureGroup("More", isExpanded: $showAdvanced) {
                VideoOptionsForm(options: $options, sections: [.audio], sourceIsHDR: input.first?.info?.isHDR ?? false)
                Picker("Frame rate", selection: $options.frameRate) {
                    ForEach(FrameRate.allCases) { Text($0.title).tag($0) }
                }
                Picker("HDR", selection: $options.hdr) {
                    ForEach(HDRMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Format", selection: $options.container) {
                    ForEach(VideoContainer.allCases) { Text($0.title).tag($0) }
                }
            }
        } result: {
            if let error { ErrorText(error) }
            VideoEstimateRow(info: input.first?.info, options: options)
            MediaJobStatus(toolID: VideoCompressTool.id)
            if let result { MediaResultView(result: result, isVideo: true) }
        }
        .acceptsFileDrops { input.add($0) }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
    }

    private func run() async {
        error = nil; result = nil
        if options.codec.isProRes { options.codec = .hevc }
        options.suffix = "compressed"
        let op = VideoOperation(inputs: input.urls, toolID: VideoCompressTool.id)
        let (r, e) = await MediaRun.run(op, options: options, title: MediaRun.title(for: input.items, verb: "Compress"))
        result = r; error = e
    }
}
