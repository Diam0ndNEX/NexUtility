import Foundation
import AVFoundation
import NexCore

/// Options of every video tool (compressor, converter, trimmer, merger). Codable: presets and History.
public struct VideoOptions: Codable, Sendable, Equatable {
    public var container: VideoContainer = .mp4
    public var codec: VideoCodec = .hevc
    public var sizeMode: VideoSizeMode = .quality
    /// 0...1 (Quality mode)
    public var quality: Double = 0.6
    /// kbps (Bitrate mode)
    public var bitrateKbps: Int = 5000
    /// MB (Target size mode)
    public var targetMB: Double = 25
    public var resolution: VideoResolution = .original
    public var customWidth: Int = 1280
    public var customHeight: Int = 720
    public var frameRate: FrameRate = .original
    public var hdr: HDRMode = .keep
    public var audioKbps: Int = 128
    public var audioMono = false
    public var edits = VideoEdits()
    /// Join all inputs into one video.
    public var merge = false
    /// Copy the streams without re-encoding when the edits allow it (trim and join only).
    public var copyStreams = false
    /// Added to the output name ("Holiday compressed.mp4").
    public var suffix = "converted"
    public init() {}

    /// Built-in presets of the compressor.
    public static func preset(_ p: VideoPreset) -> VideoOptions {
        var o = VideoOptions()
        o.suffix = "compressed"
        switch p {
        case .discord:
            o.codec = .h264; o.sizeMode = .targetSize; o.targetMB = 9.5; o.resolution = .p720; o.audioKbps = 96; o.hdr = .toSDR
        case .whatsapp:
            o.codec = .h264; o.sizeMode = .quality; o.quality = 0.45; o.resolution = .p720; o.frameRate = .fps30; o.audioKbps = 96; o.hdr = .toSDR
        case .email:
            o.codec = .h264; o.sizeMode = .targetSize; o.targetMB = 24; o.resolution = .p1080; o.audioKbps = 128; o.hdr = .toSDR
        case .archiveHEVC:
            o.codec = .hevc; o.sizeMode = .quality; o.quality = 0.7; o.resolution = .original; o.audioKbps = 160; o.hdr = .keep
        case .editProRes:
            o.container = .mov; o.codec = .proRes422; o.resolution = .original; o.audioKbps = 256; o.hdr = .toSDR; o.suffix = "ProRes"
        case .smallest:
            o.codec = .hevc; o.sizeMode = .quality; o.quality = 0.2; o.resolution = .p540; o.frameRate = .fps30; o.audioKbps = 64; o.audioMono = true; o.hdr = .toSDR
        }
        return o
    }
}

public enum VideoPreset: String, CaseIterable, Identifiable, Sendable {
    case discord, whatsapp, email, archiveHEVC, editProRes, smallest
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .discord: "Discord (under 10 MB)"
        case .whatsapp: "WhatsApp"
        case .email: "Email (under 25 MB)"
        case .archiveHEVC: "Archive HEVC"
        case .editProRes: "Edit-friendly ProRes"
        case .smallest: "Smallest file"
        }
    }
    public var symbol: String {
        switch self {
        case .discord: "bubble.left.and.bubble.right"
        case .whatsapp: "phone.bubble"
        case .email: "envelope"
        case .archiveHEVC: "archivebox"
        case .editProRes: "film.stack"
        case .smallest: "arrow.down.right.and.arrow.up.left"
        }
    }
}

/// One output file, or a file that failed (batch keeps going).
public struct MediaBatchResult: Sendable {
    public var outputs: [URL] = []
    public var failures: [(name: String, message: String)] = []
    public var notes: [String] = []
    public var summary: String {
        var s = "\(outputs.count) file\(outputs.count == 1 ? "" : "s") saved"
        if !failures.isEmpty { s += ", \(failures.count) failed" }
        return s
    }
}

/// Converts, compresses, trims or joins videos. Inputs are processed one after another (batch queue).
public struct VideoOperation: ToolOperation {
    public let inputs: [URL]
    public let toolID: String
    public let outputFolder: URL
    public init(inputs: [URL], toolID: String, outputFolder: URL? = nil) {
        self.inputs = inputs; self.toolID = toolID
        self.outputFolder = outputFolder ?? MediaFiles.folder("Video")
    }

    public func run(options: VideoOptions, context: JobContext) async throws -> MediaBatchResult {
        guard !inputs.isEmpty else { throw MediaError("Choose a video first.") }
        var result = MediaBatchResult()
        let groups: [[URL]] = options.merge ? [inputs] : inputs.map { [$0] }
        for (i, group) in groups.enumerated() {
            try context.checkCancellation()
            let name = group.count > 1 ? "Joined video" : group[0].lastPathComponent
            let base = Double(i) / Double(groups.count), span = 1 / Double(groups.count)
            let label = groups.count > 1 ? "\(i + 1) of \(groups.count): \(name)" : name
            context.report(base, label)
            do {
                let url = try await process(group, options: options, context: context) { f in
                    context.report(base + f * span, label)
                }
                result.outputs.append(url)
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

    private func process(_ urls: [URL], options: VideoOptions, context: JobContext,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        // Security-scoped access for the whole job.
        let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (u, s) in zip(urls, scoped) where s { u.stopAccessingSecurityScopedResource() } }

        var sources: [VideoComposer.Source] = []
        for (i, u) in urls.enumerated() {
            let readable = try await MediaBridge.readable(u, workspace: context.workspace) { progress((Double(i) + $0) / Double(urls.count) * 0.2) }
            sources.append(try await VideoComposer.load(readable))
        }
        guard sources.contains(where: { $0.video != nil }) else {
            throw MediaError("\(urls[0].lastPathComponent) has no video track. Use Audio Converter for sound files.")
        }
        var options = options
        if options.codec.isProRes { options.container = .mov }
        let ext = options.container.fileExtension
        let suffix = options.merge ? "" : options.suffix
        let outName = options.merge ? "Joined \(Self.stamp()).\(ext)" : MediaFiles.fileName(for: urls[0], suffix: suffix, ext: ext)
        let ffmpegOut = options.container.needsFFmpeg
        let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + (ffmpegOut ? "mov" : ext))
        /// MKV/WebM: FFmpeg makes the final file from the MOV the Apple encoders wrote.
        func finish(videoBitrate: Double, audioBitrate: Double, duration: Double, hasAudio: Bool) async throws -> URL {
            guard ffmpegOut else { return try context.commit(temp, to: outputFolder, name: outName) }
            let final = context.workspace.appendingPathComponent(UUID().uuidString + "." + ext)
            try await MediaBridge.finishVideo(temp, to: final, container: options.container, videoBitrate: videoBitrate,
                                              audioBitrate: audioBitrate, hasAudio: hasAudio, duration: duration, progress: progress)
            return try context.commit(final, to: outputFolder, name: outName)
        }

        // Lossless copy when nothing needs re-encoding.
        if options.copyStreams, canCopy(options, sources) {
            var edits = options.edits
            edits.muteRanges = []
            let media = try VideoComposer.compose(sources, edits: edits, outputSize: { $0 }, frameRate: nil, toSDR: false)
            if let track = media.composition.tracks(withMediaType: .video).first, let first = sources.first {
                track.preferredTransform = first.preferred
            }
            try await MediaExport.passthrough(media.composition, to: temp, fileType: options.container.fileType, progress: progress)
            return try await finish(videoBitrate: 0, audioBitrate: 0, duration: media.duration, hasAudio: media.hasAudio)
        }

        let first = sources[0]
        let toSDR = options.hdr == .toSDR || options.codec == .h264 || options.container == .webm
        let fps = options.frameRate.value
        var resolution = options.resolution
        let duration = MediaTimeline.outputDuration(
            sources.count == 1 ? MediaTimeline.normalizedSegments(options.edits.segments, duration: first.duration.seconds)
                               : sources.map { ClipRange(start: 0, end: $0.duration.seconds) },
            speed: min(max(options.edits.speed, 0.25), 4))
        let edited = VideoGeometry.editedSize(display: first.display, rotation: options.edits.rotation, crop: options.edits.crop)
        let effectiveFPS = min(fps ?? first.fps, first.fps)
        let audioBitrate = options.edits.removeAudio ? 0 : Double(options.audioKbps * 1000)
        var videoBitrate: Double

        switch options.sizeMode {
        case .targetSize:
            let target = Int64(options.targetMB * 1_000_000)
            videoBitrate = VideoBitrate.forTargetSize(target, duration: duration, audioBitrate: audioBitrate)
            guard videoBitrate >= 80_000 else {
                throw MediaError("\(MediaFormat.duration(duration)) of video can't fit in \(String(format: "%g", options.targetMB)) MB. Trim it or choose a bigger size.")
            }
            resolution = VideoBitrate.resolutionFor(bitrate: videoBitrate, source: edited, fps: effectiveFPS, codec: options.codec, start: resolution)
        case .bitrate:
            videoBitrate = Double(options.bitrateKbps * 1000)
        case .quality:
            let size = Self.outputSize(edited, options: options, resolution: resolution)
            videoBitrate = VideoBitrate.forQuality(options.quality, size: size, fps: effectiveFPS, codec: options.codec)
        }
        // Never ask for more than the source had (it only makes the file bigger, not better).
        if options.sizeMode == .quality, sources.count == 1, let srcRate = try? await first.video?.load(.estimatedDataRate), srcRate > 0 {
            let srcFactor = options.codec == .hevc ? 1.0 : 1.3
            videoBitrate = min(videoBitrate, Double(srcRate) * srcFactor)
        }

        let res = resolution
        let media = try VideoComposer.compose(sources, edits: options.edits,
                                              outputSize: { Self.outputSize($0, options: options, resolution: res) },
                                              frameRate: fps, toSDR: toSDR)
        let sourceRate = await Self.audioRate(sources)
        let webm = options.container == .webm
        let finalVideoBitrate = videoBitrate
        if webm { videoBitrate = max(videoBitrate * 3, 4_000_000) }   // clean intermediate; VP9 gets the real bitrate
        var settings = TranscodeSettings(fileType: options.container.fileType, codec: webm ? .hevc : options.codec, videoBitrate: videoBitrate,
                                         keepHDR: !toSDR, audioBitrate: audioBitrate, audioChannels: options.audioMono ? 1 : 2,
                                         audioSampleRate: AudioSettings.aacSampleRate(sourceRate))
        try await MediaTranscoder(media: media, settings: settings, outputURL: temp, progress: progress).run()

        // Target size: re-encode with a corrected bitrate when the encoder overshot (up to two more tries).
        if options.sizeMode == .targetSize, !webm {
            let target = Double(options.targetMB * 1_000_000)
            for _ in 0..<2 {
                let size = Double((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                guard size > target else { break }
                try context.checkCancellation()
                settings.videoBitrate *= (target / size) * 0.96
                progress(0)
                try await MediaTranscoder(media: media, settings: settings, outputURL: temp, progress: progress).run()
            }
        }
        return try await finish(videoBitrate: finalVideoBitrate, audioBitrate: audioBitrate, duration: media.duration, hasAudio: media.hasAudio)
    }

    func canCopy(_ o: VideoOptions, _ sources: [VideoComposer.Source]) -> Bool {
        guard !o.edits.changesPicture, abs(o.edits.speed - 1) < 0.001, o.edits.muteRanges.isEmpty else { return false }
        guard sources.count > 1 else { return true }
        // Joining without re-encoding needs clips that look the same to the decoder.
        let f = sources[0]
        return sources.allSatisfy { $0.natural == f.natural && $0.preferred == f.preferred && $0.hdr == f.hdr }
    }

    static func outputSize(_ edited: CGSize, options: VideoOptions, resolution: VideoResolution) -> CGSize {
        if resolution == .custom { return VideoGeometry.fit(edited, maxWidth: options.customWidth, maxHeight: options.customHeight) }
        return VideoGeometry.fit(edited, shortSide: resolution.shortSide)
    }

    static func audioRate(_ sources: [VideoComposer.Source]) async -> Double {
        for s in sources {
            if let a = s.audio, let f = try? await a.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee { return asbd.mSampleRate }
        }
        return 44_100
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: Date())
    }
}

extension VideoOperation {
    /// Estimated output size for the options (used live in the UI). nil when it can't be told (ProRes, copy).
    public static func estimate(_ info: MediaInfo, options o: VideoOptions) -> (bytes: Int64, size: CGSize)? {
        guard info.hasVideo, info.duration > 0, !o.codec.isProRes else { return nil }
        let segs = MediaTimeline.normalizedSegments(o.edits.segments, duration: info.duration)
        let duration = MediaTimeline.outputDuration(segs, speed: min(max(o.edits.speed, 0.25), 4))
        let edited = VideoGeometry.editedSize(display: info.displaySize, rotation: o.edits.rotation, crop: o.edits.crop)
        let fps = min(o.frameRate.value ?? info.frameRate, info.frameRate > 0 ? info.frameRate : 30)
        let audio = o.edits.removeAudio || info.audioTracks.isEmpty ? 0 : Double(AudioSettings.clampAAC(Double(o.audioKbps * 1000), channels: o.audioMono ? 1 : 2))
        var res = o.resolution
        var video: Double
        switch o.sizeMode {
        case .targetSize:
            video = VideoBitrate.forTargetSize(Int64(o.targetMB * 1_000_000), duration: duration, audioBitrate: audio)
            res = VideoBitrate.resolutionFor(bitrate: video, source: edited, fps: fps, codec: o.codec, start: res)
        case .bitrate:
            video = Double(o.bitrateKbps * 1000)
        case .quality:
            video = VideoBitrate.forQuality(o.quality, size: outputSize(edited, options: o, resolution: res), fps: fps, codec: o.codec)
            if info.videoBitrate > 0 { video = min(video, info.videoBitrate * (o.codec == .hevc ? 1 : 1.3)) }
        }
        let size = outputSize(edited, options: o, resolution: res)
        return (VideoBitrate.estimatedBytes(videoBitrate: video, audioBitrate: audio, duration: duration), size)
    }
}
