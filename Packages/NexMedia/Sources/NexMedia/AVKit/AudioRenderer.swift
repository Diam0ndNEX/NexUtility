import Foundation
import AVFoundation
import CoreMedia

/// Output settings for an audio file.
public struct AudioOutputSettings: Codable, Sendable, Equatable {
    public var format: AudioFormat = .m4a
    /// kbps, AAC only.
    public var bitrate: Int = 192
    public var bitrateMode: AudioBitrateMode = .vbr
    public var sampleRate: AudioSampleRate = .original
    public var channels: AudioChannels = .original
    public var bitDepth: AudioBitDepth = .b16
    public init() {}
}

/// What one pass of analysis found.
struct AudioAnalysis {
    var loudness: Double
    var peak: Float
    var sound: ClipRange?
    var detector: SilenceDetector
}

/// Decodes a composition to float PCM, measures it, and writes it with AVAudioFile (AAC, ALAC, FLAC, PCM).
struct AudioRenderer {
    let media: ComposedMedia
    let sampleRate: Double
    let channels: Int

    /// Chooses rate and channels for the output from the source and the settings.
    static func format(for settings: AudioOutputSettings, sourceRate: Double, sourceChannels: Int) -> (Double, Int) {
        var rate = settings.sampleRate == .original ? (sourceRate > 0 ? sourceRate : 44_100) : Double(settings.sampleRate.rawValue)
        if settings.format.isLossy { rate = AudioSettings.aacSampleRate(rate) }
        var ch = settings.channels.count ?? max(1, sourceChannels)
        if settings.format.isLossy || settings.format == .flac { ch = min(ch, 2) }   // keep it simple and compatible
        ch = min(ch, 8)
        return (rate, ch)
    }

    private func makeReader(range: ClipRange?) throws -> (AVAssetReader, AVAssetReaderAudioMixOutput) {
        let reader = try AVAssetReader(asset: media.composition)
        if let range {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 48_000),
                                           end: CMTime(seconds: range.end, preferredTimescale: 48_000))
        }
        let tracks = media.composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw MediaError("This file has no sound.") }
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: AudioSettings.floatPCM(sampleRate: sampleRate, channels: channels))
        out.audioMix = media.audioMix
        out.audioTimePitchAlgorithm = media.audioTimePitch
        guard reader.canAdd(out) else { throw MediaError("The sound of this file can't be decoded.") }
        reader.add(out)
        return (reader, out)
    }

    /// Calls `body` with interleaved float samples of each decoded buffer.
    private func decode(range: ClipRange?, progress: (Double) -> Void,
                        _ body: (UnsafeBufferPointer<Float>, Int) throws -> Void) throws {
        let (reader, out) = try makeReader(range: range)
        guard reader.startReading() else { throw MediaError("Reading failed: \(MediaTranscoder.describe(reader.error))") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let total = max(range?.duration ?? media.duration, 0.001)
        let start = range?.start ?? 0
        var scratch: [Float] = []
        var lastReport = -1.0
        while true {
            try Task.checkCancellation()
            guard let sb = out.copyNextSampleBuffer() else { break }
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / MemoryLayout<Float>.size
            if scratch.count < count { scratch = [Float](repeating: 0, count: count) }
            let status = scratch.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
            guard status == noErr else { continue }
            let frames = count / channels
            try scratch.withUnsafeBufferPointer { try body(UnsafeBufferPointer(rebasing: $0[0..<count]), frames) }
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds - start
            if t.isFinite, t - lastReport > total / 100 {
                lastReport = t
                progress(min(max(t / total, 0), 1))
            }
        }
        if reader.status == .failed { throw MediaError("Decoding failed: \(MediaTranscoder.describe(reader.error))") }
    }

    /// Pass 1: loudness, peak and silences.
    func analyze(thresholdDB: Double = -50, progress: (Double) -> Void) throws -> AudioAnalysis {
        var meter = LoudnessMeter(sampleRate: sampleRate, channels: channels)
        var silence = SilenceDetector(sampleRate: sampleRate, channels: channels, thresholdDB: thresholdDB)
        try decode(range: nil, progress: progress) { buf, frames in
            meter.process(buf, frames: frames)
            silence.process(buf, frames: frames)
        }
        silence.finish()
        return AudioAnalysis(loudness: meter.integrated, peak: silence.peak, sound: silence.soundRange, detector: silence)
    }

    /// Pass 2: writes `range` (or everything) to `url` with gain and fades.
    func write(to url: URL, settings: AudioOutputSettings, range: ClipRange?, envelope: GainEnvelope,
               progress: (Double) -> Void) throws {
        try? FileManager.default.removeItem(at: url)
        let fileSettings = Self.fileSettings(settings, sampleRate: sampleRate, channels: channels)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forWriting: url, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw MediaError("Can't create a \(settings.format.title) file with these settings (\(Int(sampleRate)) Hz, \(channels) ch).")
        }
        let format = file.processingFormat
        let chs = channels
        var written = 0
        try decode(range: range, progress: progress) { buf, frames in
            guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let data = pcm.floatChannelData else { return }
            pcm.frameLength = AVAudioFrameCount(frames)
            if envelope.isUnity {
                for c in 0..<chs { let d = data[c]; for f in 0..<frames { d[f] = buf[f * chs + c] } }
            } else {
                for f in 0..<frames {
                    let g = envelope.value(at: Double(written + f) / sampleRate)
                    for c in 0..<chs { data[c][f] = max(-1, min(1, buf[f * chs + c] * g)) }
                }
            }
            written += frames
            try file.write(from: pcm)
        }
        if written == 0 { throw MediaError("No sound was decoded: the selected part is empty.") }
    }

    /// AVAudioFile settings for each format.
    static func fileSettings(_ s: AudioOutputSettings, sampleRate: Double, channels: Int) -> [String: Any] {
        var d: [String: Any] = [AVFormatIDKey: s.format.formatID, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        if channels <= 2 { d[AVChannelLayoutKey] = AudioSettings.layout(channels: channels) }
        switch s.format {
        case .m4a, .m4r:
            d[AVEncoderBitRateKey] = Int(AudioSettings.clampAAC(Double(s.bitrate * 1000), channels: channels))
            d[AVEncoderBitRateStrategyKey] = s.bitrateMode == .cbr ? AVAudioBitRateStrategy_Constant : AVAudioBitRateStrategy_LongTermAverage
        case .alac, .flac:
            d[AVEncoderBitDepthHintKey] = s.bitDepth == .b16 ? 16 : 24
        case .wav, .caf, .mp3, .ogg, .opus:
            d[AVLinearPCMBitDepthKey] = s.bitDepth.rawValue
            d[AVLinearPCMIsFloatKey] = s.bitDepth == .b32
            d[AVLinearPCMIsBigEndianKey] = false
            d[AVLinearPCMIsNonInterleaved] = false
        case .aiff:
            d[AVLinearPCMBitDepthKey] = s.bitDepth == .b32 ? 32 : s.bitDepth.rawValue
            d[AVLinearPCMIsFloatKey] = false
            d[AVLinearPCMIsBigEndianKey] = true
            d[AVLinearPCMIsNonInterleaved] = false
        }
        return d
    }
}
