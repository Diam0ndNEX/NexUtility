import SwiftUI
import NexCore
import NexUI

/// Media › Extract Audio: the sound of videos as M4A (copied without quality loss when possible), FLAC, WAV...
public enum ExtractAudioTool {
    public static let id = "media.extract-audio"
    public static let info = ToolInfo(
        id: id, title: "Extract Audio",
        subtitle: "Save the sound of videos as M4A, FLAC, WAV or AIFF; lossless copy when possible",
        symbol: "waveform.path", category: .media,
        keywords: ["extract", "audio", "sound", "music", "video to audio", "mp4 to m4a", "mov to m4a", "rip", "soundtrack", "m4a", "wav", "flac", "track"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ExtractAudioView() } }
}

struct ExtractAudioView: View {
    @State private var input = MediaInputModel()
    @State private var options: AudioOptions = { var o = AudioOptions(); o.output.format = .m4a; o.output.bitrate = 192; o.copyWhenPossible = true; return o }()
    @State private var result: MediaBatchResult?
    @State private var error: String?

    private var tracks: [MediaInfo.AudioTrackInfo] { input.first?.info?.audioTracks ?? [] }

    var body: some View {
        ToolScreen(runTitle: input.items.count > 1 ? "Extract from \(input.items.count) Videos" : "Extract Audio",
                   canRun: !input.urls.isEmpty, run: { await run() }) {
            MediaInputSection(model: input, kind: .video, emptyHint: "Pick videos from Files or Photos.")
        } options: {
            AudioFormatForm(settings: $options.output, formats: [.m4a, .alac, .flac, .wav, .aiff])
            if options.output.format == .m4a {
                Toggle("Copy without re-encoding when possible", isOn: $options.copyWhenPossible)
                Text("Most phone and camera videos have AAC sound: it is copied as it is, instantly and with no quality loss.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if tracks.count > 1 {
                Picker("Sound track", selection: $options.audioTrack) {
                    ForEach(tracks) { Text($0.title).tag($0.index) }
                }
            }
            OptionHeader("Edit")
            if input.items.count <= 1 {
                AudioTrimForm(trim: $options.trim, duration: input.first?.info?.duration ?? 0)
            }
            AudioProcessingForm(options: $options, showSplit: false)
        } result: {
            if let error { ErrorText(error) }
            if let item = input.first, let info = item.info, info.audioTracks.isEmpty {
                ErrorText("\(item.url.lastPathComponent) has no sound.")
            }
            MediaJobStatus(toolID: ExtractAudioTool.id)
            if let result { MediaResultView(result: result) }
        }
        .acceptsFileDrops { input.add($0) }
        .onChange(of: input.first?.url) { options.audioTrack = 0 }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoVideo() }).value { input.add([u]) } }
    }

    private func run() async {
        error = nil; result = nil
        var o = options
        if input.items.count > 1 { o.trim = nil }
        let op = AudioOperation(inputs: input.urls, toolID: ExtractAudioTool.id)
        let (r, e) = await MediaRun.run(op, options: o, title: MediaRun.title(for: input.items, verb: "Extract audio from"))
        result = r; error = e
    }
}
