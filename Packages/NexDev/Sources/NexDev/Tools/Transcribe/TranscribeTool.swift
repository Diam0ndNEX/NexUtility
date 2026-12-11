import SwiftUI
import Speech
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Developer › Transcribe Audio: speech to text for audio and video files, with TXT, SRT and VTT export.
public enum TranscribeTool {
    public static let id = "developer.transcribe"
    public static let info = ToolInfo(
        id: id, title: "Transcribe Audio",
        subtitle: "Speech to text for audio and video files on this device, export TXT, SRT or VTT subtitles",
        symbol: "waveform.and.mic", category: .developer,
        keywords: ["transcribe", "speech to text", "voice to text", "dictation", "subtitles", "captions", "srt", "vtt",
                   "voice memo", "audio to text", "video to text", "speech recognition"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TranscribeView() } }
}

struct TranscribeView: View {
    @State private var file: URL?
    @AppStorage("dev.transcribe.locale") private var localeID = Locale.current.identifier
    @AppStorage("dev.transcribe.onDevice") private var onDeviceOnly = true
    @State private var format: SubtitleFormat = .txt
    @State private var segments: [TranscriptSegment] = []
    @State private var error: String?
    @State private var runner = JobRunner.shared
    @State private var importing = false

    private var locales: [Locale] {
        SFSpeechRecognizer.supportedLocales().sorted {
            ($0.localizedString(forIdentifier: $0.identifier) ?? "") < ($1.localizedString(forIdentifier: $1.identifier) ?? "")
        }
    }

    var body: some View {
        ToolScreen(runTitle: "Transcribe", canRun: file != nil, run: { await transcribe() }) {
            Button { importing = true } label: {
                Label(file?.lastPathComponent ?? "Choose Audio or Video", systemImage: file == nil ? "waveform.badge.plus" : "waveform")
            }
            Text("Live dictation is built into the keyboard (the mic key). This tool is for recordings and videos.")
                .font(.caption).foregroundStyle(.secondary)
        } options: {
            Picker("Language", selection: $localeID) {
                ForEach(locales, id: \.identifier) { l in
                    Text(Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier).tag(l.identifier)
                }
            }
            Toggle("On this device only", isOn: $onDeviceOnly)
            if !onDeviceOnly {
                Text("Off: Apple's servers may process the audio when the language isn't downloaded.").font(.caption).foregroundStyle(.orange)
            }
            Picker("Format", selection: $format) { ForEach(SubtitleFormat.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented)
        } result: {
            if let error { ErrorText(error) }
            if let job = runner.activeJobs.first(where: { $0.toolID == TranscribeTool.id }) {
                ProgressView(value: job.progress.fraction ?? 0) { Text(job.progress.message).font(.caption) }
                Button("Cancel", role: .cancel) { job.cancel() }
            }
            if !segments.isEmpty {
                let text = SubtitleWriter.render(segments, as: format)
                Text("\(segments.count) lines · \(TextStats.compute(SubtitleWriter.render(segments, as: .txt), detectLanguage: false).words) words")
                    .font(.caption).foregroundStyle(.secondary)
                OutputTextView(text: text, monospaced: format != .txt, fileName: "\(file?.deletingPathExtension().lastPathComponent ?? "Transcript").\(format.rawValue)")
            } else if error == nil && runner.activeJobs.isEmpty {
                HintText("Choose a recording, then Transcribe.")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, .mpeg4Audio, .mp3, .wav, .aiff]) { r in
            if case .success(let u) = r { file = u; segments = []; error = nil }
        }
        .acceptsFileDrops { urls in if let u = urls.first { file = u; segments = [] } }
    }

    private func transcribe() async {
        guard let file else { return }
        error = nil
        let status = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else {
            error = "Allow Speech Recognition for NexUtility in Settings › Privacy & Security › Speech Recognition."
            return
        }
        do {
            segments = try await runner.run(TranscribeOperation(url: file), options: .init(localeID: localeID, onDeviceOnly: onDeviceOnly),
                                            title: file.lastPathComponent, background: true) {
                JobSummary("Transcribed \($0.count) lines")
            }
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
