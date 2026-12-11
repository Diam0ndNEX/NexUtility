import Foundation
import AVFoundation
import Testing
import NexCore
@testable import NexMedia

/// End-to-end checks with small generated clips (320×180, a few seconds) so the suite stays fast.
@Suite(.serialized) struct VideoEngineTests {
    let dir: URL
    let clip: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexmedia-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        clip = dir.appendingPathComponent("clip.mov")
        try SampleMedia.makeVideo(at: clip, seconds: 3)
    }

    func run(_ inputs: [URL], _ o: VideoOptions) async throws -> MediaBatchResult {
        let ws = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let ctx = JobContext(workspace: ws) { _ in }
        return try await VideoOperation(inputs: inputs, toolID: "media.video-convert", outputFolder: dir.appendingPathComponent("out"))
            .run(options: o, context: ctx)
    }

    func duration(_ url: URL) async throws -> Double { try await AVURLAsset(url: url).load(.duration).seconds }

    @Test func probeReadsTheClip() async throws {
        let info = try await MediaProbe.probe(clip)
        #expect(info.hasVideo && info.displaySize == CGSize(width: 320, height: 180))
        #expect(abs(info.duration - 3) < 0.1)
        #expect(info.videoCodec == "H.264" && info.audioTracks.first?.codec == "AAC")
        let bad = dir.appendingPathComponent("broken.mkv")
        try Data("not a video".utf8).write(to: bad)
        await #expect(throws: MediaError.self) { _ = try await MediaProbe.probe(bad) }
    }

    @Test func convertSpeedRotateAndCrop() async throws {
        var o = VideoOptions()
        o.codec = .h264; o.container = .mp4
        o.edits.speed = 2; o.edits.rotation = .right; o.edits.crop = .none
        let r = try await run([clip], o)
        let out = try #require(r.outputs.first)
        #expect(out.pathExtension == "mp4")
        let outDuration = try await duration(out)
        #expect(abs(outDuration - 1.5) < 0.1, "2× speed of a 3 s clip lasted \(outDuration) s")
        let info = try await MediaProbe.probe(out)
        #expect(info.displaySize == CGSize(width: 180, height: 320))
        #expect(!info.audioTracks.isEmpty)

        o = VideoOptions(); o.codec = .h264; o.edits.crop = .square; o.edits.removeAudio = true
        let sq = try #require(try await run([clip], o).outputs.first)
        let sqInfo = try await MediaProbe.probe(sq)
        #expect(sqInfo.displaySize == CGSize(width: 180, height: 180) && sqInfo.audioTracks.isEmpty)
    }

    @Test func losslessTrimKeepsOnlyTheParts() async throws {
        var o = VideoOptions()
        o.copyStreams = true; o.container = .mov
        o.edits.segments = [ClipRange(start: 0.5, end: 1.5), ClipRange(start: 2, end: 2.5)]
        let out = try #require(try await run([clip], o).outputs.first)
        #expect(abs(try await duration(out) - 1.5) < 0.08)
        let info = try await MediaProbe.probe(out)
        #expect(info.videoCodec == "H.264")   // copied, same codec
    }

    @Test func mutedTrimReencodes() async throws {
        var o = VideoOptions()
        o.copyStreams = true; o.codec = .h264
        o.edits.segments = [ClipRange(start: 0, end: 2)]
        o.edits.muteRanges = [ClipRange(start: 0.5, end: 1)]
        let out = try #require(try await run([clip], o).outputs.first)
        #expect(abs(try await duration(out) - 2) < 0.1)
    }

    @Test func joinTwoClips() async throws {
        let second = dir.appendingPathComponent("second.mov")
        try SampleMedia.makeVideo(at: second, seconds: 2, size: CGSize(width: 180, height: 320), tones: nil)
        var o = VideoOptions()
        o.merge = true; o.copyStreams = true; o.codec = .h264   // different sizes: re-encoded to the first clip's frame
        let r = try await run([clip, second], o)
        #expect(r.outputs.count == 1)
        let out = try #require(r.outputs.first)
        #expect(abs(try await duration(out) - 5) < 0.15)
        #expect(try await MediaProbe.probe(out).displaySize == CGSize(width: 320, height: 180))
    }

    @Test func targetSizeIsMet() async throws {
        var o = VideoOptions()
        o.codec = .h264; o.sizeMode = .targetSize; o.targetMB = 0.12; o.audioKbps = 64
        let out = try #require(try await run([clip], o).outputs.first)
        let size = Double(try out.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        #expect(size <= 0.12 * 1_000_000 * 1.05, "\(size) bytes")
    }

    @Test func impossibleTargetIsExplained() async throws {
        var o = VideoOptions()
        o.sizeMode = .targetSize; o.targetMB = 0.001
        await #expect(throws: MediaError.self) { _ = try await run([clip], o) }
    }

    @Test func framesEverySecond() async throws {
        var o = FramesOptions()
        o.mode = .every; o.amount = 1; o.format = .png
        let ws = dir.appendingPathComponent("fw", isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let r = try await FramesOperation(input: clip, toolID: "media.video-frames").run(options: o, context: JobContext(workspace: ws) { _ in })
        defer { for u in r.outputs { try? FileManager.default.removeItem(at: u) } }
        #expect(r.outputs.count == 3)
        #expect(r.outputs.allSatisfy { $0.pathExtension == "png" })
    }

    @Test func cancelStopsTheJob() async throws {
        let task = Task { try await run([clip], VideoOptions()) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

@Suite(.serialized) struct AudioEngineTests {
    let dir: URL
    let wav: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexmedia-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        wav = dir.appendingPathComponent("tone.wav")
        // 0–1 s quiet, tone 1–2 s, quiet 2–3 s, tone 3–4 s, quiet to 5 s.
        try SampleMedia.makeAudio(at: wav, seconds: 5, tones: [
            .init(frequency: 440, amplitude: 0.1, start: 1, end: 2), .init(frequency: 660, amplitude: 0.1, start: 3, end: 4),
        ])
    }

    func run(_ inputs: [URL], _ o: AudioOptions, tool: String = "media.audio-convert") async throws -> MediaBatchResult {
        let ws = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        return try await AudioOperation(inputs: inputs, toolID: tool, outputFolder: dir.appendingPathComponent("out"))
            .run(options: o, context: JobContext(workspace: ws) { _ in })
    }

    func duration(_ url: URL) async throws -> Double {
        if let f = try? AVAudioFile(forReading: url) { return Double(f.length) / f.processingFormat.sampleRate }
        return try await AVURLAsset(url: url).load(.duration).seconds
    }

    func loudness(_ url: URL) throws -> Double {
        let f = try AVAudioFile(forReading: url)
        let fmt = f.processingFormat
        var meter = LoudnessMeter(sampleRate: fmt.sampleRate, channels: Int(fmt.channelCount))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(f.length)) else { throw MediaError("buffer") }
        try f.read(into: buf)
        let ch = Int(fmt.channelCount), n = Int(buf.frameLength)
        var inter = [Float](repeating: 0, count: n * ch)
        for c in 0..<ch { for i in 0..<n { inter[i * ch + c] = buf.floatChannelData![c][i] } }
        meter.process(inter)
        return meter.integrated
    }

    @Test(arguments: [AudioFormat.m4a, .alac, .flac, .wav, .aiff, .caf, .m4r])
    func everyFormatKeepsTheLength(_ format: AudioFormat) async throws {
        var o = AudioOptions()
        o.output.format = format
        o.keepTags = false
        let out = try #require(try await run([wav], o).outputs.first)
        #expect(out.pathExtension == format.fileExtension)
        // AAC adds priming frames that players skip; allow a little more there.
        #expect(abs(try await duration(out) - 5) < (format.isLossy ? 0.06 : 0.05), "\(format)")
    }

    @Test func normalizeHitsTheTarget() async throws {
        var o = AudioOptions()
        o.output.format = .wav; o.normalize = true; o.targetLUFS = -16
        let out = try #require(try await run([wav], o).outputs.first)
        let lufs = try loudness(out)
        #expect(abs(lufs - -16) < 1, "\(lufs)")
    }

    @Test func silenceTrimAndSplit() async throws {
        var o = AudioOptions()
        o.output.format = .wav; o.removeSilence = true
        let trimmed = try #require(try await run([wav], o).outputs.first)
        #expect(abs(try await duration(trimmed) - 3.15) < 0.1)

        o = AudioOptions(); o.output.format = .wav; o.split = .silence; o.minSilence = 0.5
        let pieces = try await run([wav], o).outputs
        #expect(pieces.count == 2)

        o = AudioOptions(); o.output.format = .wav; o.split = .fixed; o.splitSeconds = 2
        #expect(try await run([wav], o).outputs.count == 3)
    }

    @Test func trimSpeedAndJoin() async throws {
        var o = AudioOptions()
        o.output.format = .wav; o.trim = ClipRange(start: 1, end: 3); o.speed = 2
        let out = try #require(try await run([wav], o).outputs.first)
        // Time-stretching (spectral pitch keeping) pads the ends a little.
        let sped = try await duration(out)
        #expect(abs(sped - 1) < 0.2, "2× speed of a 2 s part lasted \(sped) s")

        o = AudioOptions(); o.output.format = .wav; o.merge = true
        let joined = try #require(try await run([wav, wav], o).outputs.first)
        #expect(abs(try await duration(joined) - 10) < 0.05)
    }

    @Test func extractAudioCopiesAAC() async throws {
        let clip = dir.appendingPathComponent("clip.mp4")
        try SampleMedia.makeVideo(at: clip, seconds: 2)
        var o = AudioOptions()
        o.output.format = .m4a; o.copyWhenPossible = true
        let r = try await run([clip], o, tool: "media.extract-audio")
        let out = try #require(r.outputs.first)
        #expect(r.notes.contains { $0.contains("without re-encoding") })
        #expect(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).isEmpty)
        #expect(abs(try await AVURLAsset(url: out).load(.duration).seconds - 2) < 0.1)
    }

    @Test func tagsRoundTripInM4AAndFLAC() async throws {
        for format in [AudioFormat.m4a, .flac] {
            var o = AudioOptions()
            o.output.format = format
            o.keepTags = false
            o.tags.title = "Night Drive"; o.tags.artist = "Nex"; o.tags.album = "Tests"
            let art = Data([0xFF, 0xD8, 0xFF, 0xDB, 0, 1, 2, 3, 0xFF, 0xD9])
            let r = try await AudioOperation(inputs: [wav], toolID: "media.audio-convert", artwork: art, outputFolder: dir.appendingPathComponent("out"))
                .run(options: o, context: JobContext(workspace: { let u = dir.appendingPathComponent(UUID().uuidString); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()) { _ in })
            let out = try #require(r.outputs.first)
            let back = await AudioTagIO.read(out)
            #expect(back.title == "Night Drive" && back.artist == "Nex" && back.album == "Tests", "\(format)")
            #expect(back.artwork == art, "\(format)")
            #expect(abs(try await duration(out) - 5) < 0.06, "\(format) still plays after tagging")
        }
    }

    @Test func silentFileIsExplained() async throws {
        let quiet = dir.appendingPathComponent("quiet.wav")
        try SampleMedia.makeAudio(at: quiet, seconds: 1, tones: [])
        var o = AudioOptions(); o.output.format = .wav; o.removeSilence = true
        await #expect(throws: MediaError.self) { _ = try await run([quiet], o) }
    }
}

/// Formats only FFmpeg handles: WebM/MKV in and out, MP3/OGG/Opus out.
@Suite(.serialized) struct FFmpegBridgeTests {
    let dir: URL
    let clip: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexmedia-ff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        clip = dir.appendingPathComponent("clip.mov")
        try SampleMedia.makeVideo(at: clip, seconds: 2)
    }

    func context() throws -> JobContext {
        let ws = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        return JobContext(workspace: ws) { _ in }
    }

    @Test func webmRoundTrip() async throws {
        var o = VideoOptions()
        o.container = .webm; o.quality = 0.4
        let webm = try #require(try await VideoOperation(inputs: [clip], toolID: "media.video-convert", outputFolder: dir)
            .run(options: o, context: try context()).outputs.first)
        #expect(webm.pathExtension == "webm")
        let info = try await MediaProbe.probe(webm)
        #expect(info.needsFFmpeg && info.videoCodec == "VP9" && info.audioTracks.first?.codec == "Opus")
        #expect(abs(info.duration - 2) < 0.15)

        // And back: WebM in, MP4 out (the bridge converts it for AVFoundation first).
        var back = VideoOptions()
        back.codec = .h264; back.container = .mp4
        let mp4 = try #require(try await VideoOperation(inputs: [webm], toolID: "media.video-convert", outputFolder: dir)
            .run(options: back, context: try context()).outputs.first)
        let mp4Info = try await MediaProbe.probe(mp4)
        #expect(!mp4Info.needsFFmpeg && mp4Info.displaySize == CGSize(width: 320, height: 180))
        #expect(abs(mp4Info.duration - 2) < 0.15)
    }

    @Test func mkvIsAStreamCopy() async throws {
        var o = VideoOptions()
        o.container = .mkv; o.copyStreams = true
        let mkv = try #require(try await VideoOperation(inputs: [clip], toolID: "media.video-trim", outputFolder: dir)
            .run(options: o, context: try context()).outputs.first)
        let info = try await MediaProbe.probe(mkv)
        #expect(mkv.pathExtension == "mkv" && info.videoCodec == "H.264")
    }

    @Test(arguments: [AudioFormat.mp3, .ogg, .opus])
    func lossyFFmpegFormats(_ format: AudioFormat) async throws {
        let wav = dir.appendingPathComponent("tone.wav")
        try SampleMedia.makeAudio(at: wav, seconds: 3)
        var o = AudioOptions()
        o.output.format = format; o.output.bitrate = 128; o.keepTags = false
        o.tags.title = "Tone"; o.tags.artist = "Nex"
        let out = try #require(try await AudioOperation(inputs: [wav], toolID: "media.audio-convert", artwork: Data([0xFF, 0xD8, 0xFF, 0xD9]), outputFolder: dir)
            .run(options: o, context: try context()).outputs.first)
        #expect(out.pathExtension == format.fileExtension)
        let info = try await MediaProbe.probe(out)
        #expect(abs(info.duration - 3) < 0.1, "\(format) \(info.duration)")
        if format == .mp3 {
            let tags = try ID3Tags.read(out)
            #expect(tags.title == "Tone" && tags.artist == "Nex" && tags.artwork != nil)
        }
        // Opus/OGG files come back in through the bridge.
        var again = AudioOptions(); again.output.format = .wav
        let wavBack = try #require(try await AudioOperation(inputs: [out], toolID: "media.audio-convert", outputFolder: dir)
            .run(options: again, context: try context()).outputs.first)
        #expect(abs(try await AVURLAsset(url: wavBack).load(.duration).seconds - 3) < 0.15)
    }
}
