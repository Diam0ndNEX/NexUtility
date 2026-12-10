import Foundation
import CoreGraphics
import Testing
@testable import NexMedia

/// Pure maths of the video and audio tools (fast, no media files).
@Suite struct MediaTimelineTests {
    @Test func segmentsAreCleaned() {
        let s = MediaTimeline.normalizedSegments([ClipRange(start: 5, end: 8), ClipRange(start: -1, end: 2), ClipRange(start: 7, end: 12),
                                                  ClipRange(start: 3, end: 3.01)], duration: 10)
        #expect(s == [ClipRange(start: 0, end: 2), ClipRange(start: 5, end: 10)])
        #expect(MediaTimeline.normalizedSegments([], duration: 4) == [ClipRange(start: 0, end: 4)])
        #expect(MediaTimeline.outputDuration(s, speed: 2) == 3.5)
    }

    @Test func muteRangesFollowCutsAndSpeed() {
        let segs = [ClipRange(start: 0, end: 2), ClipRange(start: 5, end: 10)]
        let m = MediaTimeline.mapToOutput([ClipRange(start: 1, end: 6)], segments: segs, speed: 2)
        // 1–2 s → 0.5–1; 5–6 s → (2+0)/2 = 1 … 1.5
        #expect(m == [ClipRange(start: 0.5, end: 1), ClipRange(start: 1, end: 1.5)])
    }

    @Test func fixedChunks() {
        let c = MediaTimeline.fixedChunks(duration: 125, length: 60)
        #expect(c.map(\.start) == [0, 60, 120])
        let d = MediaTimeline.fixedChunks(duration: 120.5, length: 60)
        #expect(d.count == 2 && d.last?.end == 120.5)   // tiny tail joins the last piece
    }
}

@Suite struct VideoGeometryTests {
    @Test func cropAndFit() {
        #expect(VideoGeometry.cropRect(CGSize(width: 1920, height: 1080), aspect: .portrait9x16).size == CGSize(width: 608, height: 1080))
        #expect(VideoGeometry.cropRect(CGSize(width: 1920, height: 1080), aspect: .square).size == CGSize(width: 1080, height: 1080))
        #expect(VideoGeometry.fit(CGSize(width: 3840, height: 2160), shortSide: 720) == CGSize(width: 1280, height: 720))
        #expect(VideoGeometry.fit(CGSize(width: 1080, height: 1920), shortSide: 720) == CGSize(width: 720, height: 1280))
        #expect(VideoGeometry.fit(CGSize(width: 640, height: 360), shortSide: 1080) == CGSize(width: 640, height: 360))  // no upscale
        #expect(VideoGeometry.fit(CGSize(width: 1920, height: 1080), maxWidth: 1000, maxHeight: 1000) == CGSize(width: 1000, height: 562))
    }

    @Test func portraitClipFillsCanvas() {
        // An iPhone portrait clip: stored 1920×1080, rotated 90° by its transform.
        let preferred = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let canvas = CGSize(width: 720, height: 1280)
        let t = VideoGeometry.transform(natural: CGSize(width: 1920, height: 1080), preferred: preferred, rotation: .none,
                                        flipHorizontal: false, flipVertical: false, crop: .none, fitInto: canvas)
        let r = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(t)
        #expect(abs(r.minX) < 0.5 && abs(r.minY) < 0.5 && abs(r.width - 720) < 0.5 && abs(r.height - 1280) < 0.5)
    }

    @Test func rotateAndFlipStayOnCanvas() {
        for rot in VideoRotation.allCases {
            for flip in [false, true] {
                let edited = VideoGeometry.editedSize(display: CGSize(width: 640, height: 360), rotation: rot, crop: .none)
                let t = VideoGeometry.transform(natural: CGSize(width: 640, height: 360), preferred: .identity, rotation: rot,
                                                flipHorizontal: flip, flipVertical: false, crop: .none, fitInto: edited)
                let r = CGRect(x: 0, y: 0, width: 640, height: 360).applying(t)
                #expect(abs(r.minX) < 0.5 && abs(r.minY) < 0.5 && abs(r.width - edited.width) < 0.5, "\(rot) flip \(flip)")
            }
        }
    }

    @Test func bitrateMaths() {
        let b = VideoBitrate.forTargetSize(10_000_000, duration: 60, audioBitrate: 96_000)
        #expect(abs(b - 1_150_666) < 10)
        #expect(VideoBitrate.forTargetSize(1000, duration: 600, audioBitrate: 128_000) == 0)
        // 1 Mbps can't carry 4K: the step-down lands on a smaller resolution.
        let r = VideoBitrate.resolutionFor(bitrate: 1_000_000, source: CGSize(width: 3840, height: 2160), fps: 30, codec: .h264, start: .original)
        #expect(r == .p540 || r == .p480)
        let est = VideoBitrate.estimatedBytes(videoBitrate: 1_000_000, audioBitrate: 128_000, duration: 10)
        #expect(est == 1_435_000)
    }
}

@Suite struct AudioDSPTests {
    private func sine(_ freq: Double, amp: Double, seconds: Double, rate: Double, channels: Int) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n * channels)
        for i in 0..<n {
            let v = Float(amp * sin(2 * .pi * freq * Double(i) / rate))
            for c in 0..<channels { out[i * channels + c] = v }
        }
        return out
    }

    @Test func loudnessOfReferenceSine() {
        // EBU: a 1 kHz sine at -20 dBFS in one channel reads about -23 LUFS; in both channels 3 dB more.
        var mono = LoudnessMeter(sampleRate: 48_000, channels: 1)
        mono.process(sine(1000, amp: 0.1, seconds: 4, rate: 48_000, channels: 1))
        #expect(abs(mono.integrated - -23.0) < 0.3, "\(mono.integrated)")
        var stereo = LoudnessMeter(sampleRate: 44_100, channels: 2)
        stereo.process(sine(1000, amp: 0.1, seconds: 4, rate: 44_100, channels: 2))
        #expect(abs(stereo.integrated - -20.0) < 0.3, "\(stereo.integrated)")
        var silent = LoudnessMeter(sampleRate: 44_100, channels: 1)
        silent.process([Float](repeating: 0, count: 44_100))
        #expect(silent.integrated == -.infinity)
    }

    @Test func silenceIsFound() throws {
        let rate = 8000.0
        var s = sine(300, amp: 0.3, seconds: 4, rate: rate, channels: 1)
        for i in 0..<Int(rate) { s[i] = 0 }                                  // 0–1 s quiet
        for i in Int(2 * rate)..<Int(3 * rate) { s[i] = 0 }                  // 2–3 s quiet
        var d = SilenceDetector(sampleRate: rate, channels: 1, thresholdDB: -50)
        d.process(s)
        d.finish()
        let sound = try #require(d.soundRange)
        #expect(abs(sound.start - 1) < 0.02 && abs(sound.end - 4) < 0.02)
        let pieces = d.pieces(minimumSilence: 0.5, total: 4)
        #expect(pieces.count == 2)
        #expect(abs(d.peak - 0.3) < 0.01)
    }

    @Test func gainIsLimitedByPeak() {
        let g = Loudness.gain(measured: -30, target: -14, peak: 0.5)
        #expect(g.limited)
        #expect(abs(Double(g.gain) * 0.5 - pow(10, -1.0 / 20)) < 0.001)
        let h = Loudness.gain(measured: -20, target: -23, peak: 0.9)
        #expect(!h.limited && abs(Double(h.gain) - pow(10, -3.0 / 20)) < 0.001)
        let e = GainEnvelope(gain: 1, fadeIn: 2, fadeOut: 2, duration: 10)
        #expect(e.value(at: 0) == 0 && e.value(at: 1) == 0.5 && e.value(at: 5) == 1 && e.value(at: 9) == 0.5)
    }
}

@Suite struct AudioTagFormatTests {
    @Test func id3RoundTripKeepsTheSound() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("id3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("a.mp3"), mid = dir.appendingPathComponent("b.mp3"), out = dir.appendingPathComponent("c.mp3")
        let sound = Data((0..<5000).map { UInt8($0 % 251) })
        try (ID3Tags.tagData({ var t = AudioTags(); t.title = "Old"; return t }()) + sound).write(to: src)
        var t = AudioTags()
        t.title = "Café Ünïcode ♪"; t.artist = "Nex"; t.album = "Tests"; t.track = "3/12"; t.year = "2026"; t.genre = "Ambient"
        t.comment = "Hello"; t.artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4])
        try ID3Tags.write(t, from: src, to: mid)
        try ID3Tags.write(t, from: mid, to: out)            // rewriting replaces, never stacks tags
        let back = try ID3Tags.read(out)
        #expect(back == t)
        let h = try FileHandle(forReadingFrom: out)
        let size = try ID3Tags.tagSize(h); try h.close()
        #expect(try Data(contentsOf: out).subdata(in: size..<(size + sound.count)) == sound)
        #expect(ID3Tags.genre("(17)") == "Rock" && ID3Tags.genre("(17)Rock") == "Rock")
    }

    @Test func vorbisCommentsRoundTrip() {
        var t = AudioTags(); t.title = "Ünïcode"; t.artist = "A"; t.track = "7"
        var back = AudioTags()
        FLACTags.apply(vorbis: FLACTags.vorbisBlock(t), to: &back)
        #expect(back == t)
        #expect(FLACTags.picture(FLACTags.pictureBlock(Data([9, 8, 7]))) == Data([9, 8, 7]))
    }
}
