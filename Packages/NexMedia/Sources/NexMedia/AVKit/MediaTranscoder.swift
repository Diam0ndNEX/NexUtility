import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

/// Encoder settings for one transcode.
struct TranscodeSettings {
    var fileType: AVFileType
    var codec: VideoCodec?            // nil = no video in the output
    var videoBitrate: Double
    var keepHDR: Bool
    var audioBitrate: Double          // AAC; 0 = no audio
    var audioChannels: Int            // 1 or 2
    var audioSampleRate: Double
    var optimizeForNetwork = true
    var metadata: [AVMetadataItem] = []
}

/// Reads a composition with AVAssetReader and writes it with AVAssetWriter: full control over bitrate,
/// size and colour, streaming (never loads the file), with progress and cancellation.
final class MediaTranscoder: @unchecked Sendable {
    private let media: ComposedMedia
    private let settings: TranscodeSettings
    private let outputURL: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?

    init(media: ComposedMedia, settings: TranscodeSettings, outputURL: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.media = media; self.settings = settings; self.outputURL = outputURL; self.progress = progress
    }

    private var started = false
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    private func cancel() {
        lock.lock(); cancelled = true; let r = started ? reader : nil; lock.unlock()
        r?.cancelReading()
    }

    func run() async throws {
        try? FileManager.default.removeItem(at: outputURL)
        let reader = try AVAssetReader(asset: media.composition)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: settings.fileType)
        writer.shouldOptimizeForNetworkUse = settings.optimizeForNetwork && settings.fileType != .mov
        writer.metadata = settings.metadata
        self.reader = reader; self.writer = writer

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)] = []   // Bool = is video

        if let codec = settings.codec, let vc = media.videoComposition {
            let vTracks = try await media.composition.loadTracks(withMediaType: .video)
            let hdr = settings.keepHDR && media.isHDR && codec != .h264
            let pixelFormat = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let out = AVAssetReaderVideoCompositionOutput(videoTracks: vTracks, videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            out.videoComposition = vc
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw MediaError("This video can't be read for re-encoding.") }
            reader.add(out)
            let vSettings = videoSettings(codec: codec, size: vc.renderSize, hdr: hdr)
            guard writer.canApply(outputSettings: vSettings, forMediaType: .video) else {
                throw MediaError("\(codec.title) at \(Int(vc.renderSize.width))×\(Int(vc.renderSize.height)) isn't supported on this device or in \(settings.fileType == .mov ? "MOV" : "this container").")
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaError("Can't write \(codec.title) into this container.") }
            writer.add(input)
            pairs.append((out, input, true))
        }

        if settings.audioBitrate > 0, media.hasAudio {
            let aTracks = try await media.composition.loadTracks(withMediaType: .audio)
            let channels = max(1, min(settings.audioChannels, 2))
            let rate = settings.audioSampleRate
            let out = AVAssetReaderAudioMixOutput(audioTracks: aTracks, audioSettings: AudioSettings.pcm(sampleRate: rate, channels: channels))
            out.audioMix = media.audioMix
            out.audioTimePitchAlgorithm = media.audioTimePitch
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw MediaError("The sound of this file can't be read.") }
            reader.add(out)
            var aSettings = AudioSettings.aac(bitrate: settings.audioBitrate, sampleRate: rate, channels: channels)
            if !writer.canApply(outputSettings: aSettings, forMediaType: .audio) {
                aSettings = AudioSettings.aac(bitrate: channels == 1 ? 64_000 : 128_000, sampleRate: rate, channels: channels)
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaError("Can't write AAC audio into this container.") }
            writer.add(input)
            pairs.append((out, input, false))
        }
        guard !pairs.isEmpty else { throw MediaError("Nothing to write: the result would have no picture and no sound.") }

        try await withTaskCancellationHandler {
            try await pump(reader: reader, writer: writer, pairs: pairs)
        } onCancel: {
            self.cancel()
        }
    }

    private func pump(reader: AVAssetReader, writer: AVAssetWriter, pairs: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)]) async throws {
        // startReading raises if the reader was cancelled first, so check before.
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        let began = reader.startReading()   // under the lock, so cancel() can't slip in between
        started = true
        lock.unlock()
        guard began else {
            throw MediaError("Reading failed: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        if isCancelled { reader.cancelReading(); writer.cancelWriting(); throw CancellationError() }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw MediaError("Writing failed: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        writer.startSession(atSourceTime: .zero)
        let total = max(media.duration, 0.001)
        let hasVideo = pairs.contains { $0.2 }
        let progress = self.progress

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            for (index, (output, input, isVideo)) in pairs.enumerated() {
                group.enter()
                let queue = DispatchQueue(label: "nexutility.transcode.\(index)")
                let state = PumpState()
                input.requestMediaDataWhenReady(on: queue) { [self] in
                    guard !state.finished else { return }
                    while input.isReadyForMoreMediaData {
                        if self.isCancelled {
                            state.finished = true; input.markAsFinished(); group.leave(); return
                        }
                        guard let buffer = output.copyNextSampleBuffer() else {
                            state.finished = true; input.markAsFinished(); group.leave(); return
                        }
                        if !input.append(buffer) {
                            state.finished = true; reader.cancelReading(); input.markAsFinished(); group.leave(); return
                        }
                        if isVideo || !hasVideo {
                            let t = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                            if t.isFinite, t - state.lastReport > total / 200 {
                                state.lastReport = t
                                progress(min(t / total, 0.999))
                            }
                        }
                    }
                }
            }
            group.notify(queue: .global()) { [self] in
                if self.isCancelled {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: self.outputURL)
                    cont.resume(throwing: CancellationError())
                } else if writer.status == .failed {
                    let e = writer.error
                    reader.cancelReading()
                    writer.cancelWriting()
                    cont.resume(throwing: MediaError("Encoding failed: \(Self.describe(e))"))
                } else if reader.status == .failed {
                    let e = reader.error
                    writer.cancelWriting()
                    cont.resume(throwing: MediaError("Reading the source failed: \(Self.describe(e))"))
                } else {
                    // End exactly at the composition's length (speed changes, AAC padding).
                    if media.duration > 0 { writer.endSession(atSourceTime: CMTime(seconds: media.duration, preferredTimescale: 600)) }
                    writer.finishWriting {
                        if writer.status == .completed {
                            progress(1)
                            cont.resume()
                        } else {
                            cont.resume(throwing: MediaError("Saving failed: \(Self.describe(writer.error))"))
                        }
                    }
                }
            }
        }
    }

    static func describe(_ error: Error?) -> String {
        guard let error else { return "unknown error" }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) || ns.code == -11_807 {   // AVErrorDiskFull
            return "not enough free storage"
        }
        return ns.localizedFailureReason ?? ns.localizedDescription
    }

    private func videoSettings(codec: VideoCodec, size: CGSize, hdr: Bool) -> [String: Any] {
        var s: [String: Any] = [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ]
        if !codec.isProRes {
            var props: [String: Any] = [
                AVVideoAverageBitRateKey: Int(max(settings.videoBitrate, 100_000)),
                AVVideoExpectedSourceFrameRateKey: Int(media.frameRate.rounded()),
                AVVideoMaxKeyFrameIntervalKey: Int(max(media.frameRate.rounded(), 1) * 2),
                AVVideoAllowFrameReorderingKey: true,
            ]
            if codec == .h264 {
                props[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
                props[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
            } else if hdr {
                props[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else {
                props[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
            }
            s[AVVideoCompressionPropertiesKey] = props
        }
        s[AVVideoColorPropertiesKey] = hdr
            ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
               AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
               AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            : [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
               AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
               AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        return s
    }
}

/// Per-input state of the pump (only touched on that input's serial queue).
private final class PumpState: @unchecked Sendable {
    var finished = false
    var lastReport = 0.0
}

/// Audio settings dictionaries.
enum AudioSettings {
    static func layout(channels: Int) -> Data {
        var l = AudioChannelLayout()
        l.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        return Data(bytes: &l, count: MemoryLayout<AudioChannelLayout>.size)
    }

    /// Interleaved 16-bit PCM for writers (AAC input).
    static func pcm(sampleRate: Double, channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM,
         AVSampleRateKey: sampleRate,
         AVNumberOfChannelsKey: channels,
         AVChannelLayoutKey: layout(channels: channels),
         AVLinearPCMBitDepthKey: 16,
         AVLinearPCMIsFloatKey: false,
         AVLinearPCMIsBigEndianKey: false,
         AVLinearPCMIsNonInterleaved: false]
    }

    /// 32-bit float PCM (what the audio processor works in).
    static func floatPCM(sampleRate: Double, channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM,
         AVSampleRateKey: sampleRate,
         AVNumberOfChannelsKey: channels,
         AVChannelLayoutKey: layout(channels: channels),
         AVLinearPCMBitDepthKey: 32,
         AVLinearPCMIsFloatKey: true,
         AVLinearPCMIsBigEndianKey: false,
         AVLinearPCMIsNonInterleaved: false]
    }

    static func aac(bitrate: Double, sampleRate: Double, channels: Int, strategy: String = AVAudioBitRateStrategy_Constant) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC,
         AVSampleRateKey: sampleRate,
         AVNumberOfChannelsKey: channels,
         AVChannelLayoutKey: layout(channels: channels),
         AVEncoderBitRateKey: Int(clampAAC(bitrate, channels: channels)),
         AVEncoderBitRateStrategyKey: strategy]
    }

    /// AAC encoder limits (Apple's encoder refuses values outside these).
    static func clampAAC(_ bitrate: Double, channels: Int) -> Double {
        channels == 1 ? min(max(bitrate, 32_000), 160_000) : min(max(bitrate, 64_000), 320_000)
    }

    /// AAC supports up to 48 kHz.
    static func aacSampleRate(_ source: Double) -> Double {
        guard source > 0 else { return 44_100 }
        if source > 48_000 { return 48_000 }
        if source < 22_050 { return 22_050 }
        return source
    }
}
