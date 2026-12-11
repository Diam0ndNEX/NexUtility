import SwiftUI
import NexCore
import NexUI

/// Media › Join Videos: clips one after another in one video, lossless when they match.
public enum VideoMergeTool {
    public static let id = "media.video-merge"
    public static let info = ToolInfo(
        id: id, title: "Join Videos",
        subtitle: "Put clips one after another in one video; lossless when they match",
        symbol: "rectangle.stack.badge.plus", category: .media,
        keywords: ["merge", "join", "combine", "concatenate", "append", "stitch", "video", "clips", "montage"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { VideoMergeView() } }
}

struct VideoMergeView: View {
    @State private var input = MediaInputModel()
    @State private var options: VideoOptions = { var o = VideoOptions(); o.merge = true; o.copyStreams = true; o.quality = 0.7; o.codec = .hevc; return o }()
    @State private var result: MediaBatchResult?
    @State private var error: String?
    @State private var editMode: EditMode = .inactive

    var body: some View {
        ToolScreen(runTitle: "Join \(input.items.count) Clips", canRun: input.urls.count >= 2, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, reorderable: true,
                              emptyHint: "Pick two or more clips. Drag to change the order; the first clip sets the frame size.")
            if input.items.count > 1 {
                Button(editMode.isEditing ? "Done Reordering" : "Reorder") { withAnimation { editMode = editMode.isEditing ? .inactive : .active } }
            }
        } options: {
            Toggle("Fast and lossless when possible", isOn: $options.copyStreams)
            Text(matchNote).font(.caption).foregroundStyle(.secondary)
            Picker("Format", selection: $options.container) {
                ForEach(VideoContainer.allCases) { Text($0.title).tag($0) }
            }
            OptionHeader("When re-encoding")
            Picker("Codec", selection: $options.codec) {
                Text("HEVC").tag(VideoCodec.hevc); Text("H.264").tag(VideoCodec.h264)
            }
            MediaSlider(title: "Quality", value: $options.quality, range: 0...1, format: VideoOptionsForm.qualityText)
            Picker("Resolution", selection: $options.resolution) {
                ForEach(VideoResolution.allCases.filter { $0 != .custom }) { Text($0.title).tag($0) }
            }
            Toggle("Remove sound", isOn: $options.edits.removeAudio)
        } result: {
            if let error { ErrorText(error) }
            if input.items.count > 1 {
                Label("Total \(MediaFormat.duration(input.totalDuration))", systemImage: "clock").font(.callout.weight(.semibold))
            }
            MediaJobStatus(toolID: VideoMergeTool.id)
            if let result { MediaResultView(result: result, isVideo: true) }
        }
        .environment(\.editMode, $editMode)
        .acceptsFileDrops { input.add($0) }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
    }

    private var matchNote: String {
        let infos = input.items.compactMap(\.info)
        guard infos.count > 1 else { return "Clips with the same size, codec and orientation are joined without re-encoding." }
        let same = infos.allSatisfy { $0.displaySize == infos[0].displaySize && $0.videoCodec == infos[0].videoCodec && $0.isHDR == infos[0].isHDR }
        return same ? "These clips match: they will be joined without re-encoding."
            : "These clips differ in size or codec, so they will be re-encoded to match the first clip."
    }

    private func run() async {
        error = nil; result = nil
        let op = VideoOperation(inputs: input.urls, toolID: VideoMergeTool.id)
        let (r, e) = await MediaRun.run(op, options: options, title: "Join \(input.urls.count) clips")
        result = r; error = e
    }
}
