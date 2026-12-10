import Foundation
import AVFoundation

/// Bridges FFmpeg and AVFoundation: files Apple can't read are converted to a MOV first (streams copied when
/// the codecs allow it, so it is fast), and formats Apple can't write are made from an intermediate file at the end.
/// Every tool keeps working the same way for MKV, WebM, OGG, MP3 output and so on.
enum MediaBridge {
    /// Extensions AVFoundation never reads (skip the slow failing attempt).
    static let ffmpegOnly: Set<String> = ["mkv", "mka", "webm", "avi", "flv", "f4v", "wmv", "wma", "asf", "ogg", "oga", "ogv",
                                          "opus", "ape", "wv", "mpg", "mpeg", "vob", "ts", "mts", "m2ts", "3g2", "rm", "rmvb",
                                          "dv", "amr", "ac3", "dts", "tta", "spx", "mxf", "nut", "divx", "xvid"]

    static func forceFFmpeg(_ url: URL) -> Bool { ffmpegOnly.contains(url.pathExtension.lowercased()) }

    /// A file AVFoundation can read: `url` itself, or a converted copy in `workspace`.
    static func readable(_ url: URL, workspace: URL, audioOnly: Bool = false,
                         progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        if !forceFFmpeg(url) {
            let asset = AVURLAsset(url: url)
            if (try? await asset.load(.isReadable)) == true, !((try? await asset.load(.tracks)) ?? []).isEmpty { return url }
        }
        guard let info = MediaFFmpeg.probe(url) else { throw MediaProbe.unsupported(url) }
        let dir = workspace.appendingPathComponent("bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent
        let out = dir.appendingPathComponent(base + ".mov")
        let args = arguments(for: info, input: url, output: out, audioOnly: audioOnly || !info.hasVideo)
        try await MediaFFmpeg.run(args, duration: info.duration, progress: progress)
        return out
    }

    /// ffmpeg arguments that turn anything into an Apple-friendly MOV.
    static func arguments(for info: MediaInfo, input: URL, output: URL, audioOnly: Bool) -> [String] {
        var a = ["-i", input.path]
        if audioOnly {
            a += ["-vn", "-map", "0:a"]
        } else {
            a += ["-map", "0:v:0", "-map", "0:a?"]
            switch info.videoCodec {
            case "H.264":
                a += ["-c:v", "copy"]
            case "HEVC":
                a += ["-c:v", "copy", "-tag:v", "hvc1"]
            default:
                // Near-lossless intermediate on the hardware encoder.
                let pixels = Double(max(info.displaySize.width * info.displaySize.height, 640 * 360))
                let fps = info.frameRate > 0 ? info.frameRate : 30
                let rate = min(max(pixels * fps * 0.12, 2_000_000), 60_000_000)
                a += ["-c:v", "hevc_videotoolbox", "-b:v", String(Int(rate)), "-tag:v", "hvc1", "-pix_fmt", "yuv420p"]
            }
        }
        // Sound: AAC, ALAC and PCM can stay; anything else becomes lossless ALAC (or AAC next to video).
        let copyable = info.audioTracks.allSatisfy { ["AAC", "ALAC", "PCM"].contains($0.codec) }
        if !info.audioTracks.isEmpty {
            a += copyable ? ["-c:a", "copy"] : (audioOnly ? ["-c:a", "alac"] : ["-c:a", "aac", "-b:a", "320k"])
        }
        a += ["-dn", "-sn", "-map_metadata", "0", "-f", "mov", output.path]
        return a
    }

    // MARK: Output formats Apple can't write

    /// Encodes an intermediate audio file (WAV) to MP3, OGG Vorbis or Opus.
    static func encodeAudio(_ input: URL, to output: URL, format: AudioFormat, settings: AudioOutputSettings, tags: AudioTags,
                            duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        var a = ["-i", input.path, "-map", "0:a"]
        let kbps = settings.bitrate
        switch format {
        case .mp3:
            a += ["-c:a", "libmp3lame"]
            a += settings.bitrateMode == .cbr ? ["-b:a", "\(kbps)k"] : ["-q:a", String(lameQuality(kbps))]
            a += ["-id3v2_version", "3"]
        case .ogg:
            a += ["-c:a", "libvorbis"]
            a += settings.bitrateMode == .cbr ? ["-b:a", "\(kbps)k"] : ["-q:a", String(vorbisQuality(kbps))]
        case .opus:
            a += ["-c:a", "libopus", "-b:a", "\(min(kbps, 256))k", "-vbr", settings.bitrateMode == .cbr ? "off" : "on", "-ar", "48000"]
        default:
            throw MediaError("\(format.title) doesn't need FFmpeg.")
        }
        for (k, v) in [("title", tags.title), ("artist", tags.artist), ("album", tags.album), ("album_artist", tags.albumArtist),
                       ("genre", tags.genre), ("date", tags.year), ("track", tags.track), ("comment", tags.comment)]
            where !v.trimmingCharacters(in: .whitespaces).isEmpty {
            a += ["-metadata", "\(k)=\(v)"]
        }
        a.append(output.path)
        try await MediaFFmpeg.run(a, duration: duration, progress: progress)
    }

    /// LAME VBR quality for a target bitrate (V0 ≈ 245 kbps … V9 ≈ 65 kbps).
    static func lameQuality(_ kbps: Int) -> Int {
        let table = [(245, 0), (225, 1), (190, 2), (175, 3), (165, 4), (130, 5), (115, 6), (100, 7), (85, 8)]
        return table.first { kbps >= $0.0 }?.1 ?? 9
    }

    /// Vorbis quality for a target bitrate (q3 ≈ 112 … q10 ≈ 500 kbps).
    static func vorbisQuality(_ kbps: Int) -> Int {
        let table = [(500, 10), (320, 9), (256, 8), (224, 7), (192, 6), (160, 5), (128, 4), (112, 3), (96, 2), (80, 1)]
        return table.first { kbps >= $0.0 }?.1 ?? 0
    }

    /// Turns an intermediate MOV into MKV (stream copy) or WebM (VP9 + Opus).
    static func finishVideo(_ input: URL, to output: URL, container: VideoContainer, videoBitrate: Double, audioBitrate: Double,
                            hasAudio: Bool, duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        var a = ["-i", input.path, "-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0"]
        switch container {
        case .mkv:
            a += ["-c", "copy"]
        case .webm:
            a += ["-c:v", "libvpx-vp9", "-b:v", String(Int(max(videoBitrate, 150_000))), "-deadline", "good", "-cpu-used", "4",
                  "-row-mt", "1", "-pix_fmt", "yuv420p"]
            if hasAudio { a += ["-c:a", "libopus", "-b:a", String(Int(max(audioBitrate, 48_000))), "-ar", "48000"] }
        default:
            throw MediaError("\(container.title) doesn't need FFmpeg.")
        }
        a.append(output.path)
        try await MediaFFmpeg.run(a, duration: duration, progress: progress)
    }
}
