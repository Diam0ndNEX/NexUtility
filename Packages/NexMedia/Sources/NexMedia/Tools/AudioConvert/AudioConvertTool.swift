import SwiftUI
import NexCore
import NexUI

/// Media › Audio Converter: formats, quality, loudness, fades, silence, speed, trim, join and split.
public enum AudioConvertTool {
    public static let id = "media.audio-convert"
    public static let info = ToolInfo(
        id: id, title: "Audio Converter",
        subtitle: "M4A, FLAC, ALAC, WAV, AIFF, ringtones; normalize, fade, trim, join, split",
        symbol: "waveform.badge.plus", category: .media,
        keywords: ["audio", "convert", "m4a", "aac", "flac", "alac", "wav", "aiff", "caf", "m4r", "ringtone", "mp3 to m4a",
                   "normalize", "loudness", "lufs", "volume", "fade", "trim", "cut", "join", "merge", "combine", "split",
                   "silence", "speed", "pitch", "podcast", "sample rate", "mono", "stereo", "bitrate"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { AudioConvertView() } }
}

struct AudioConvertView: View {
    @State private var input = MediaInputModel()
    @State private var options = AudioOptions.preset(.music)
    @State private var result: MediaBatchResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: runTitle, canRun: !input.urls.isEmpty, run: { await run() }) {
            MediaInputSection(model: input, kind: .audio, reorderable: options.merge,
                              emptyHint: "Pick audio files, or videos to convert their sound. MP3, M4A, WAV, AIFF, FLAC, CAF and video files work.")
        } options: {
            MediaPresetMenu(toolID: AudioConvertTool.id, options: $options, builtins: AudioPreset.allCases,
                            title: \.title, symbol: \.symbol, make: AudioOptions.preset)
            AudioFormatForm(settings: $options.output)
            if input.items.count > 1 {
                Toggle("Join into one file", isOn: $options.merge)
            }
            OptionHeader("Edit")
            if input.items.count <= 1 || !options.merge {
                AudioTrimForm(trim: $options.trim, duration: input.first?.info?.duration ?? 0)
            }
            AudioProcessingForm(options: $options)
            if options.output.format.supportsTags {
                OptionHeader("Tags")
                Toggle("Keep tags from the source", isOn: $options.keepTags)
                AudioTagFields(tags: $options.tags)
            }
        } result: {
            if let error { ErrorText(error) }
            if let info = input.first?.info, input.items.count == 1 {
                Text(info.summary).font(.caption).foregroundStyle(.secondary)
            }
            MediaJobStatus(toolID: AudioConvertTool.id)
            if let result { MediaResultView(result: result) }
        }
        .acceptsFileDrops { input.add($0) }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoAudio() }).value { input.add([u]) } }
    }

    private var runTitle: String {
        if options.merge && input.items.count > 1 { return "Join \(input.items.count) Files" }
        return input.items.count > 1 ? "Convert \(input.items.count) Files" : "Convert"
    }

    private func run() async {
        error = nil; result = nil
        var o = options
        if input.items.count < 2 { o.merge = false }
        if o.merge { o.trim = nil }
        let op = AudioOperation(inputs: input.urls, toolID: AudioConvertTool.id)
        let (r, e) = await MediaRun.run(op, options: o, title: MediaRun.title(for: input.items, verb: o.merge ? "Join" : "Convert"))
        result = r; error = e
    }
}
