import Foundation
import AVFoundation
import NexCore

/// How the audio converter splits its output.
public enum AudioSplitMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case none, silence, fixed
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "Don't split"
        case .silence: "At silences"
        case .fixed: "Every N seconds"
        }
    }
}

/// Options of the audio converter, extractor, joiner and splitter.
public struct AudioOptions: Codable, Sendable, Equatable {
    public var output = AudioOutputSettings()
    /// Part to keep (source seconds); nil = all.
    public var trim: ClipRange?
    public var speed: Double = 1
    public var keepPitch = true
    public var normalize = false
    public var targetLUFS: Double = -16
    public var fadeIn: Double = 0
    public var fadeOut: Double = 0
    public var removeSilence = false
    public var silenceThreshold: Double = -50
    public var split: AudioSplitMode = .none
    public var splitSeconds: Double = 60
    public var minSilence: Double = 1.5
    /// Join every input into one file.
    public var merge = false
    /// Audio track of a video with several (0 = first).
    public var audioTrack = 0
    /// Copy AAC sound into M4A without re-encoding when nothing else changes.
    public var copyWhenPossible = true
    public var keepTags = true
    public var tags = AudioTags()
    public var suffix = ""
    public init() {}

    var needsProcessing: Bool {
        normalize || fadeIn > 0 || fadeOut > 0 || removeSilence || abs(speed - 1) > 0.001 || split != .none || merge
    }

    public static func preset(_ p: AudioPreset) -> AudioOptions {
        var o = AudioOptions()
        switch p {
        case .podcast:
            o.output.format = .m4a; o.output.bitrate = 64; o.output.channels = .mono; o.output.sampleRate = .hz44100
            o.normalize = true; o.targetLUFS = -16; o.removeSilence = true
        case .voiceMemo:
            o.output.format = .m4a; o.output.bitrate = 96; o.output.channels = .mono; o.normalize = true; o.targetLUFS = -16
        case .lossless:
            o.output.format = .flac; o.output.bitDepth = .b24
        case .ringtone:
            o.output.format = .m4r; o.output.bitrate = 192; o.trim = ClipRange(start: 0, end: 30); o.fadeOut = 1.5; o.fadeIn = 0.3
        case .music:
            o.output.format = .m4a; o.output.bitrate = 256; o.output.bitrateMode = .vbr
        case .loudnessStreaming:
            o.output.format = .m4a; o.output.bitrate = 256; o.normalize = true; o.targetLUFS = -14
        }
        return o
    }
}

public enum AudioPreset: String, CaseIterable, Identifiable, Sendable {
    case podcast, voiceMemo, lossless, ringtone, music, loudnessStreaming
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .podcast: "Podcast mono 64 kbps"
        case .voiceMemo: "Voice memo to M4A"
        case .lossless: "Lossless FLAC"
        case .ringtone: "Ringtone (30 s, M4R)"
        case .music: "Music AAC 256 kbps"
        case .loudnessStreaming: "Streaming loudness (−14 LUFS)"
        }
    }
    public var symbol: String {
        switch self {
        case .podcast: "mic"
        case .voiceMemo: "waveform"
        case .lossless: "waveform.badge.checkmark"
        case .ringtone: "bell"
        case .music: "music.note"
        case .loudnessStreaming: "speaker.wave.3"
        }
    }
}

/// Converts audio (also the sound of videos): format, quality, loudness, fades, trims, speed, joins and splits.
public struct AudioOperation: ToolOperation {
    public let inputs: [URL]
    public let toolID: String
    /// Cover image for the tags (kept out of the Codable options so History stays small).
    public var artwork: Data?
    public let outputFolder: URL

    public init(inputs: [URL], toolID: String, artwork: Data? = nil, outputFolder: URL? = nil) {
        self.inputs = inputs; self.toolID = toolID; self.artwork = artwork
        self.outputFolder = outputFolder ?? MediaFiles.folder("Audio")
    }

    public func run(options: AudioOptions, context: JobContext) async throws -> MediaBatchResult {
        guard !inputs.isEmpty else { throw MediaError("Choose an audio or video file first.") }
        var result = MediaBatchResult()
        let groups: [[URL]] = options.merge ? [inputs] : inputs.map { [$0] }
        for (i, group) in groups.enumerated() {
            try context.checkCancellation()
            let name = group.count > 1 ? "Joined audio" : group[0].lastPathComponent
            let base = Double(i) / Double(groups.count), span = 1 / Double(groups.count)
            let label = groups.count > 1 ? "\(i + 1) of \(groups.count): \(name)" : name
            context.report(base, label)
            do {
                let r = try await process(group, options: options, context: context) { f in context.report(base + f * span, label) }
                result.outputs += r.outputs
                result.notes += r.notes
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if groups.count == 1 { throw error }
                result.failures.append((name, error.localizedDescription))
            }
        }
        if result.outputs.isEmpty, let f = result.failures.first { throw MediaError("\(f.name): \(f.message)") }
        return result
    }

    private func process(_ urls: [URL], options: AudioOptions, context: JobContext,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> MediaBatchResult {
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (u, s) in zip(urls, scoped) where s { u.stopAccessingSecurityScopedResource() } }

        var sources: [VideoComposer.Source] = []
        for u in urls {
            let readable = try await MediaBridge.readable(u, workspace: context.workspace, audioOnly: true) { progress($0 * 0.15) }
            sources.append(try await VideoComposer.load(readable, audioTrack: options.audioTrack))
        }
        guard sources.contains(where: { $0.audio != nil }) else {
            throw MediaError("\(urls[0].lastPathComponent) has no sound.")
        }
        var out = MediaBatchResult()
        let fmt = options.output.format
        let baseName: String = {
            if options.merge { return "Joined \(VideoOperation.stamp())" }
            let b = urls[0].deletingPathExtension().lastPathComponent
            return options.suffix.isEmpty ? b : "\(b) \(options.suffix)"
        }()

        // Tags: the source's (when kept) with the typed ones on top.
        var tags = options.tags
        tags.artwork = artwork
        if options.keepTags, fmt.supportsTags { tags = tags.filling(from: await AudioTagIO.read(urls[0])) }

        var edits = VideoEdits()
        if let trim = options.trim, sources.count == 1 { edits.segments = [trim] }
        edits.speed = options.speed
        edits.keepPitch = options.keepPitch
        let media = try VideoComposer.compose(sources, edits: edits, outputSize: { $0 }, frameRate: nil, toSDR: true, includeVideo: false)
        guard media.hasAudio else { throw MediaError("\(urls[0].lastPathComponent) has no sound.") }

        // Fast path: AAC copied into M4A unchanged.
        if fmt == .m4a, options.copyWhenPossible, !options.needsProcessing, options.output.channels == .original,
           options.output.sampleRate == .original, sources.count == 1, await Self.isAAC(sources[0]) {
            let temp = context.workspace.appendingPathComponent(UUID().uuidString + ".m4a")
            try await MediaExport.passthrough(media.composition, to: temp, fileType: .m4a,
                                              metadata: tags.isEmpty ? nil : AudioTagIO.mp4Items(tags), progress: progress)
            out.outputs.append(try context.commit(temp, to: outputFolder, name: "\(baseName).m4a"))
            out.notes.append("Sound copied without re-encoding (no quality loss).")
            return out
        }

        let (srcRate, srcCh) = await Self.sourceFormat(sources)
        let (rate, ch) = AudioRenderer.format(for: options.output, sourceRate: srcRate, sourceChannels: srcCh)
        let renderer = AudioRenderer(media: media, sampleRate: rate, channels: ch)
        let total = media.duration

        // Pass 1 when the result depends on the whole file.
        var gain: Float = 1
        var ranges: [ClipRange] = [ClipRange(start: 0, end: total)]
        let analyzes = options.normalize || options.removeSilence || options.split == .silence
        let analysisShare = analyzes ? 0.35 : 0
        if analyzes {
            let a = try renderer.analyze(thresholdDB: options.silenceThreshold) { progress($0 * analysisShare) }
            if options.normalize {
                let g = Loudness.gain(measured: a.loudness, target: options.targetLUFS, peak: a.peak)
                gain = g.gain
                if a.loudness.isFinite {
                    out.notes.append(String(format: "Loudness %.1f LUFS → %.1f LUFS%@", a.loudness,
                                            a.loudness + 20 * log10(Double(max(g.gain, 1e-6))), g.limited ? " (limited to keep peaks under −1 dB)" : ""))
                }
            }
            if options.removeSilence {
                guard let sound = a.sound else { throw MediaError("The file is silent (nothing above \(Int(options.silenceThreshold)) dB).") }
                ranges = [ClipRange(start: max(0, sound.start - 0.05), end: min(total, sound.end + 0.1))]
            }
            if options.split == .silence {
                let pieces = a.detector.pieces(minimumSilence: options.minSilence, total: total)
                if pieces.isEmpty { throw MediaError("The file is silent (nothing above \(Int(options.silenceThreshold)) dB).") }
                ranges = pieces
                if pieces.count == 1 { out.notes.append("No silence of \(String(format: "%g", options.minSilence)) s or longer was found, so the file wasn't split.") }
            }
        }
        if options.split == .fixed {
            let len = max(options.splitSeconds, 1)
            let r = ranges[0]
            ranges = MediaTimeline.fixedChunks(duration: r.duration, length: len).map { ClipRange(start: r.start + $0.start, end: r.start + $0.end) }
        }

        let ext = fmt.fileExtension
        // AVAudioFile picks the file type from the extension; FFmpeg formats start as a 32-bit float WAV.
        let writeExt = fmt == .m4r ? "m4a" : fmt.needsFFmpeg ? "wav" : ext
        var writeSettings = options.output
        if fmt.needsFFmpeg { writeSettings.format = .wav; writeSettings.bitDepth = .b32 }
        for (i, range) in ranges.enumerated() {
            try context.checkCancellation()
            let env = GainEnvelope(gain: gain, fadeIn: options.fadeIn, fadeOut: options.fadeOut, duration: range.duration)
            let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + writeExt)
            let lo = analysisShare + (1 - analysisShare) * Double(i) / Double(ranges.count)
            let span = (1 - analysisShare) / Double(ranges.count)
            let fullRange = ranges.count == 1 && range.start <= 0.001 && range.end >= total - 0.001
            let renderShare = fmt.needsFFmpeg ? 0.45 : 0.9
            try renderer.write(to: temp, settings: writeSettings, range: fullRange ? nil : range, envelope: env) { progress(lo + $0 * span * renderShare) }
            var final = temp
            var pieceTags = tags
            if ranges.count > 1 { pieceTags.track = String(i + 1); if !pieceTags.title.isEmpty { pieceTags.title += " (\(i + 1))" } }
            if fmt.needsFFmpeg {
                let encoded = context.workspace.appendingPathComponent(UUID().uuidString + "." + ext)
                try await MediaBridge.encodeAudio(temp, to: encoded, format: fmt, settings: options.output, tags: pieceTags,
                                                  duration: range.duration / max(options.speed, 0.01)) { progress(lo + span * (0.45 + $0 * 0.5)) }
                try? FileManager.default.removeItem(at: temp)
                final = encoded
                if fmt == .mp3, pieceTags.artwork != nil {
                    final = try await AudioTagIO.write(pieceTags, to: encoded, workspace: context.workspace) { _ in }
                }
            } else if fmt.supportsTags, !tags.isEmpty {
                final = try await AudioTagIO.write(pieceTags, to: temp, workspace: context.workspace) { _ in }
            }
            if fmt == .m4r, fmt.fileExtension != final.pathExtension {
                let renamed = context.workspace.appendingPathComponent(UUID().uuidString + ".m4r")
                try FileManager.default.moveItem(at: final, to: renamed)
                final = renamed
            }
            let name = ranges.count > 1 ? String(format: "%@ %02d.%@", baseName, i + 1, ext) : "\(baseName).\(ext)"
            out.outputs.append(try context.commit(final, to: outputFolder, name: name))
        }
        if fmt == .m4r, total > 40 || (ranges.first?.duration ?? 0) > 40 {
            out.notes.append("iPhone ringtones can be at most 40 seconds; trim it to use it as a ringtone.")
        }
        progress(1)
        return out
    }

    static func isAAC(_ s: VideoComposer.Source) async -> Bool {
        guard let a = s.audio, let f = try? await a.load(.formatDescriptions).first else { return false }
        return MediaProbe.codecName(CMFormatDescriptionGetMediaSubType(f)) == "AAC"
    }

    static func sourceFormat(_ sources: [VideoComposer.Source]) async -> (Double, Int) {
        var rate = 0.0, ch = 0
        for s in sources {
            if let a = s.audio, let f = try? await a.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                rate = max(rate, asbd.mSampleRate)
                ch = max(ch, Int(asbd.mChannelsPerFrame))
            }
        }
        return (rate > 0 ? rate : 44_100, ch > 0 ? ch : 2)
    }
}
