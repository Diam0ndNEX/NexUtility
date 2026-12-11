import Foundation
import AVFoundation
import CoreMedia

/// Edits applied to the picture and timeline (shared by the converter, compressor, trimmer and merger).
public struct VideoEdits: Codable, Sendable, Equatable {
    /// Parts of the clip to keep (source seconds). Empty = all. Only used with one input.
    public var segments: [ClipRange] = []
    /// 0.25 ... 4
    public var speed: Double = 1
    /// With a speed change: keep the voice at its normal pitch.
    public var keepPitch: Bool = true
    /// Sections to silence (source seconds).
    public var muteRanges: [ClipRange] = []
    public var removeAudio = false
    public var rotation: VideoRotation = .none
    public var flipHorizontal = false
    public var flipVertical = false
    public var crop: CropAspect = .none
    public init() {}

    var changesPicture: Bool { rotation != .none || flipHorizontal || flipVertical || crop != .none }
}

/// An AVComposition plus everything the reader needs to render it.
struct ComposedMedia {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition?
    let audioMix: AVMutableAudioMix?
    let duration: Double
    /// Size before scaling to the output resolution (after rotation and crop).
    let editedSize: CGSize
    let frameRate: Double
    let isHDR: Bool
    let hasAudio: Bool
    let audioTimePitch: AVAudioTimePitchAlgorithm
}

enum VideoComposer {
    struct Source {
        let asset: AVURLAsset
        let video: AVAssetTrack?
        let audio: AVAssetTrack?
        let duration: CMTime
        let natural: CGSize
        let preferred: CGAffineTransform
        let display: CGSize
        let fps: Double
        let hdr: Bool
    }

    static func load(_ url: URL, audioTrack: Int = 0) async throws -> Source {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard (try? await asset.load(.isReadable)) == true else { throw MediaProbe.unsupported(url) }
        let duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audios = try await asset.loadTracks(withMediaType: .audio)
        let audio = audios.indices.contains(audioTrack) ? audios[audioTrack] : audios.first
        var natural = CGSize.zero, preferred = CGAffineTransform.identity, fps = 30.0, hdr = false
        if let video {
            let (n, p, f, c) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics)
            natural = n; preferred = p; fps = f > 0 ? Double(f) : 30; hdr = c.contains(.containsHDRVideo)
        }
        let r = CGRect(origin: .zero, size: natural).applying(preferred)
        return Source(asset: asset, video: video, audio: audio, duration: duration, natural: natural, preferred: preferred,
                      display: CGSize(width: abs(r.width), height: abs(r.height)), fps: fps, hdr: hdr)
    }

    /// Builds the composition. One input: segments, speed, mute ranges, picture edits. Several inputs: joined one
    /// after another (picture edits apply to each), each fitted into the first clip's frame.
    static func compose(_ sources: [Source], edits: VideoEdits, outputSize: (CGSize) -> CGSize,
                        frameRate: Double?, toSDR: Bool, includeVideo: Bool = true) throws -> ComposedMedia {
        guard let first = sources.first else { throw MediaError("Choose a video first.") }
        let comp = AVMutableComposition()
        let wantsVideo = includeVideo && sources.contains { $0.video != nil }
        let vTrack = wantsVideo ? comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        let wantsAudio = !edits.removeAudio && sources.contains { $0.audio != nil }
        let aTrack = wantsAudio ? comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil

        // Kept pieces in source time, per source.
        var pieces: [(source: Source, range: ClipRange)] = []
        if sources.count == 1 {
            let segs = MediaTimeline.normalizedSegments(edits.segments, duration: first.duration.seconds)
            pieces = segs.map { (first, $0) }
        } else {
            pieces = sources.map { ($0, ClipRange(start: 0, end: $0.duration.seconds)) }
        }
        guard !pieces.isEmpty else { throw MediaError("Nothing left to export: the kept part is empty.") }

        let timescale: CMTimeScale = 600
        var cursor = CMTime.zero
        var clipStarts: [(CMTime, Source)] = []
        for (src, range) in pieces {
            let start = CMTime(seconds: range.start, preferredTimescale: timescale)
            let dur = CMTime(seconds: range.duration, preferredTimescale: timescale)
            let tr = CMTimeRange(start: start, duration: dur)
            if let vTrack, let v = src.video { try vTrack.insertTimeRange(tr, of: v, at: cursor) }
            if let aTrack {
                if let a = src.audio { try aTrack.insertTimeRange(tr, of: a, at: cursor) } else { aTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: dur)) }
            }
            clipStarts.append((cursor, src))
            cursor = cursor + dur
        }
        let total = cursor
        let speed = min(max(edits.speed, 0.25), 4)
        var outDuration = total
        if abs(speed - 1) > 0.001 {
            outDuration = CMTimeMultiplyByFloat64(total, multiplier: 1 / speed)
            comp.scaleTimeRange(CMTimeRange(start: .zero, duration: total), toDuration: outDuration)
            clipStarts = clipStarts.map { (CMTimeMultiplyByFloat64($0.0, multiplier: 1 / speed), $0.1) }
        }

        // Picture.
        let edited = VideoGeometry.editedSize(display: first.display, rotation: edits.rotation, crop: edits.crop)
        var videoComposition: AVMutableVideoComposition?
        let sourceFPS = min(max(first.fps, 1), 240)
        let fps = frameRate.map { min($0, sourceFPS) } ?? sourceFPS
        let isHDR = sources.contains { $0.hdr }
        if let vTrack {
            let render = outputSize(edited)
            let vc = AVMutableVideoComposition()
            vc.renderSize = render
            vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps.rounded())))
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: outDuration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
            for (at, src) in clipStarts where src.video != nil {
                let t = VideoGeometry.transform(natural: src.natural, preferred: src.preferred, rotation: edits.rotation,
                                                flipHorizontal: edits.flipHorizontal, flipVertical: edits.flipVertical,
                                                crop: edits.crop, fitInto: render)
                layer.setTransform(t, at: at)
            }
            instruction.layerInstructions = [layer]
            vc.instructions = [instruction]
            if toSDR || !isHDR {
                vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
                vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
                vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            } else {
                vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
                vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_2100_HLG
                vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
            }
            videoComposition = vc
        }

        // Sound: mute sections.
        var mix: AVMutableAudioMix?
        if let aTrack, !edits.muteRanges.isEmpty, sources.count == 1 {
            let segs = MediaTimeline.normalizedSegments(edits.segments, duration: first.duration.seconds)
            let mapped = MediaTimeline.mapToOutput(edits.muteRanges, segments: segs, speed: speed)
            let params = AVMutableAudioMixInputParameters(track: aTrack)
            params.setVolume(1, at: .zero)
            for r in mapped {
                params.setVolume(0, at: CMTime(seconds: r.start, preferredTimescale: timescale))
                params.setVolume(1, at: CMTime(seconds: r.end, preferredTimescale: timescale))
            }
            let m = AVMutableAudioMix()
            m.inputParameters = [params]
            mix = m
        }
        return ComposedMedia(composition: comp, videoComposition: videoComposition, audioMix: mix, duration: outDuration.seconds,
                             editedSize: edited, frameRate: fps, isHDR: isHDR && !toSDR, hasAudio: aTrack != nil,
                             audioTimePitch: edits.keepPitch ? .spectral : .varispeed)
    }
}
