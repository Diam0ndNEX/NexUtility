import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia

/// Generates small test clips (unit tests, and sample input for the screenshot tour in demo mode).
public enum SampleMedia {
    /// A tone description: `frequency` Hz at `amplitude` (0...1) between `start` and `end` seconds; silence elsewhere.
    public struct Tone: Sendable {
        public var frequency: Double
        public var amplitude: Double
        public var start: Double
        public var end: Double
        public init(frequency: Double = 440, amplitude: Double = 0.3, start: Double = 0, end: Double = .infinity) {
            self.frequency = frequency; self.amplitude = amplitude; self.start = start; self.end = end
        }
    }

    static func sample(_ tones: [Tone], at t: Double) -> Float {
        var v = 0.0
        for tone in tones where t >= tone.start && t < tone.end { v += tone.amplitude * sin(2 * .pi * tone.frequency * t) }
        return Float(v)
    }

    /// Writes an audio file (format from the extension: wav, aiff, caf, m4a, flac).
    public static func makeAudio(at url: URL, seconds: Double, sampleRate: Double = 44_100, channels: Int = 2,
                                 tones: [Tone] = [Tone()]) throws {
        try? FileManager.default.removeItem(at: url)
        let ext = url.pathExtension.lowercased()
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        switch ext {
        case "m4a": settings[AVFormatIDKey] = kAudioFormatMPEG4AAC; settings[AVEncoderBitRateKey] = 128_000
        case "flac": settings[AVFormatIDKey] = kAudioFormatFLAC
        case "aiff", "aif": settings[AVFormatIDKey] = kAudioFormatLinearPCM; settings[AVLinearPCMBitDepthKey] = 16; settings[AVLinearPCMIsBigEndianKey] = true; settings[AVLinearPCMIsFloatKey] = false
        default: settings[AVFormatIDKey] = kAudioFormatLinearPCM; settings[AVLinearPCMBitDepthKey] = 16; settings[AVLinearPCMIsBigEndianKey] = false; settings[AVLinearPCMIsFloatKey] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = Int(seconds * sampleRate)
        let chunk = 8192
        var done = 0
        while done < total {
            let n = min(chunk, total - done)
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n)),
                  let data = buf.floatChannelData else { break }
            buf.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                let v = sample(tones, at: Double(done + i) / sampleRate)
                for c in 0..<channels { data[c][i] = v }
            }
            try file.write(from: buf)
            done += n
        }
    }

    /// Writes an H.264 video (MOV or MP4) with a moving bar and an optional tone track.
    public static func makeVideo(at url: URL, seconds: Double, size: CGSize = CGSize(width: 320, height: 180), fps: Int32 = 30,
                                 tones: [Tone]? = [Tone()], transform: CGAffineTransform = .identity) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        vInput.expectsMediaDataInRealTime = false
        vInput.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(vInput)
        let rate = 44_100.0
        var aInput: AVAssetWriterInput?
        if tones != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            aInput = a
        }
        guard writer.startWriting() else { throw writer.error ?? MediaError("Can't write the sample video.") }
        writer.startSession(atSourceTime: .zero)

        let frames = Int(seconds * Double(fps))
        let audioChunk = 4410
        let audioTotal = Int(seconds * rate)
        var audioDone = 0
        var format: CMAudioFormatDescription?
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
                                               mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)

        // Feed whichever input is ready. Waiting on one input while the writer wants the other deadlocks
        // (AVAssetWriter interleaves audio and video).
        func appendAudioChunk() {
            guard let aInput, let format, let tones else { audioDone = audioTotal; return }
            let n = min(audioChunk, audioTotal - audioDone)
            var pcm = [Int16](repeating: 0, count: n * 2)
            for i in 0..<n {
                let v = Int16(max(-1, min(1, sample(tones, at: Double(audioDone + i) / rate))) * 32_767)
                pcm[2 * i] = v; pcm[2 * i + 1] = v
            }
            var block: CMBlockBuffer?
            let bytes = n * 4
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
            guard let block else { audioDone = audioTotal; return }
            _ = pcm.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                 sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(audioDone), timescale: CMTimeScale(rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &sb)
            if let sb { _ = aInput.append(sb) }
            audioDone += n
        }

        var frame = 0
        var videoFinished = false, audioFinished = aInput == nil
        var idle = 0
        while !videoFinished || !audioFinished {
            if writer.status == .failed { throw writer.error ?? MediaError("Writing the sample failed.") }
            var progressed = false
            if !videoFinished, vInput.isReadyForMoreMediaData {
                if frame < frames {
                    guard let pool = adaptor.pixelBufferPool else { throw MediaError("No pixel buffer pool.") }
                    var pb: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                    if let pb {
                        draw(pb, size: size, progress: Double(frame) / Double(max(frames - 1, 1)))
                        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
                    }
                    frame += 1
                } else {
                    vInput.markAsFinished(); videoFinished = true
                }
                progressed = true
            }
            if !audioFinished, let aInput, aInput.isReadyForMoreMediaData {
                if audioDone < audioTotal { appendAudioChunk() } else { aInput.markAsFinished(); audioFinished = true }
                progressed = true
            }
            if progressed { idle = 0 } else {
                usleep(1000); idle += 1
                if idle > 20_000 { throw MediaError("Writing the sample timed out.") }
            }
        }
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed { throw writer.error ?? MediaError("Finishing the sample failed.") }
    }

    private static func draw(_ pb: CVPixelBuffer, size: CGSize, progress: Double) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        // Dark teal background, cyan bar moving left to right, a white square marking the top-left corner.
        ctx.setFillColor(CGColor(red: 0.04, green: 0.09, blue: 0.13, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(CGColor(red: 0.13, green: 0.83, blue: 0.93, alpha: 1))
        let w = size.width / 6
        ctx.fill(CGRect(x: (size.width - w) * progress, y: size.height * 0.3, width: w, height: size.height * 0.4))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: size.height - size.height / 6, width: size.height / 6, height: size.height / 6))
    }

    /// Sample files for demo mode (screenshot tour), created once in Caches.
    public static func demoVideo() -> URL? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NexMediaDemo", isDirectory: true)
        let url = dir.appendingPathComponent("Beach day.mov")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (try? makeVideo(at: url, seconds: 4, size: CGSize(width: 480, height: 270))) != nil ? url : nil
    }

    public static func demoAudio() -> URL? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NexMediaDemo", isDirectory: true)
        let url = dir.appendingPathComponent("Interview.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tones = [Tone(frequency: 220, amplitude: 0.25, start: 0.5, end: 4), Tone(frequency: 330, amplitude: 0.2, start: 5.5, end: 9)]
        return (try? makeAudio(at: url, seconds: 10, tones: tones)) != nil ? url : nil
    }
}
