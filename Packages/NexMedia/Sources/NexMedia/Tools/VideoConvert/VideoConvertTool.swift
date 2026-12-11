import SwiftUI
import NexCore
import NexUI

/// Media › Video Converter: container, codec, resolution, frame rate, HDR to SDR, rotate, flip, crop, speed, sound.
public enum VideoConvertTool {
    public static let id = "media.video-convert"
    public static let info = ToolInfo(
        id: id, title: "Video Converter",
        subtitle: "MP4, MOV, HEVC, H.264, ProRes; resize, rotate, crop, speed, HDR to SDR",
        symbol: "arrow.triangle.2.circlepath.camera", category: .media,
        keywords: ["convert", "video", "mp4", "mov", "m4v", "hevc", "h265", "h264", "prores", "rotate", "flip", "mirror", "crop",
                   "aspect", "resize", "resolution", "4k", "1080p", "720p", "frame rate", "fps", "hdr", "sdr", "speed", "slow motion",
                   "fast forward", "mute", "remove audio", "vertical", "square"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { VideoConvertView() } }
}

struct VideoConvertView: View {
    @State private var input = MediaInputModel()
    @State private var options: VideoOptions = {
        var o = VideoOptions(); o.codec = .h264; o.container = .mp4; o.suffix = "converted"; o.quality = 0.7; return o
    }()
    @State private var result: MediaBatchResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: input.items.count > 1 ? "Convert \(input.items.count) Videos" : "Convert", canRun: !input.urls.isEmpty, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, emptyHint: "Pick videos from Files or Photos. Each one is converted with the same settings.")
        } options: {
            MediaPresetMenu(toolID: VideoConvertTool.id, options: $options, builtins: VideoPreset.allCases,
                            title: \.title, symbol: \.symbol, make: { var o = VideoOptions.preset($0); o.suffix = "converted"; return o })
            VideoOptionsForm(options: $options, sections: [.format, .size], sourceIsHDR: isHDR)
            OptionHeader("Picture")
            VideoOptionsForm(options: $options, sections: [.picture, .transform], sourceIsHDR: isHDR)
            OptionHeader("Speed and sound")
            VideoOptionsForm(options: $options, sections: [.speed, .audio], sourceIsHDR: isHDR)
        } result: {
            if let error { ErrorText(error) }
            VideoEstimateRow(info: input.first?.info, options: options)
            MediaJobStatus(toolID: VideoConvertTool.id)
            if let result { MediaResultView(result: result, isVideo: true) }
        }
        .acceptsFileDrops { input.add($0) }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
    }

    private var isHDR: Bool { input.items.contains { $0.info?.isHDR == true } }

    private func run() async {
        error = nil; result = nil
        options.suffix = "converted"
        let op = VideoOperation(inputs: input.urls, toolID: VideoConvertTool.id)
        let (r, e) = await MediaRun.run(op, options: options, title: MediaRun.title(for: input.items, verb: "Convert"))
        result = r; error = e
    }
}
