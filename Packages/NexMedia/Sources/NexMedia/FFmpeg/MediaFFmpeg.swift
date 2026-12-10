import Foundation
import ffmpegkit

/// FFmpeg (LGPL build of FFmpegKit, dynamic frameworks) for what Apple's frameworks can't do:
/// reading MKV, WebM, AVI, FLV, WMV, OGG, Opus, WMA..., and writing MP3, OGG Vorbis, Opus, MKV and WebM.
/// Everything else stays on AVFoundation (hardware encoders, faster, better battery).
enum MediaFFmpeg {
    /// Runs ffmpeg with `arguments` (no leading "ffmpeg"). `duration` (seconds of output) drives progress.
    static func run(_ arguments: [String], duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        let args = ["-hide_banner", "-nostdin", "-y"] + arguments
        let box = SessionBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                _ = FFmpegKit.execute(withArgumentsAsync: args, withCompleteCallback: { session in
                    guard let session else { cont.resume(throwing: MediaError("FFmpeg didn't start.")); return }
                    let rc = session.getReturnCode()
                    if ReturnCode.isSuccess(rc) {
                        progress(1)
                        cont.resume()
                    } else if ReturnCode.isCancel(rc) || box.cancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(throwing: MediaError(Self.explain(session.getOutput() ?? "")))
                    }
                }, withLogCallback: nil, withStatisticsCallback: { stats in
                    guard let stats else { return }
                    box.id = stats.getSessionId()
                    guard duration > 0 else { return }
                    progress(min(max(stats.getTime() / 1000 / duration, 0), 0.999))
                })
                if box.cancelled { FFmpegKit.cancel() }
            }
        } onCancel: {
            box.cancelled = true
            // The session id arrives with the first statistics; before that, stop every FFmpeg run
            // (media jobs run one at a time).
            if let id = box.id { FFmpegKit.cancel(id) } else { FFmpegKit.cancel() }
        }
    }

    /// The last useful lines of FFmpeg's log, in plain words where we can.
    static func explain(_ log: String) -> String {
        let lines = log.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let lower = log.lowercased()
        if lower.contains("no space left") { return "Not enough free storage." }
        if lower.contains("invalid data found") { return "The file is damaged or isn't a media file FFmpeg knows." }
        if lower.contains("does not contain any stream") || lower.contains("output file does not contain any stream") {
            return "The file has nothing that can be converted (no sound or picture)."
        }
        let tail = lines.suffix(3).joined(separator: " ")
        return "Conversion failed: \(tail.isEmpty ? "unknown error" : String(tail.prefix(300)))"
    }

    // MARK: Probe

    /// Media info for files AVFoundation can't open.
    static func probe(_ url: URL) -> MediaInfo? {
        guard let session = FFprobeKit.getMediaInformation(url.path), let info = session.getMediaInformation() else { return nil }
        let duration = Double(info.getDuration() ?? "") ?? 0
        let size = Int64(info.getSize() ?? "") ?? ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0)
        var display = CGSize.zero, fps = 0.0, vRate = 0.0, vCodec: String?, hasVideo = false, hdr = false
        var audio: [MediaInfo.AudioTrackInfo] = []
        for case let s as StreamInformation in info.getStreams() ?? [] {
            let props = s.getAllProperties() ?? [:]
            switch s.getType() {
            case "video":
                // Cover art in audio files is a "video" stream with one frame; skip it.
                if let disp = props["disposition"] as? [String: Any], (disp["attached_pic"] as? NSNumber)?.intValue == 1 { continue }
                guard !hasVideo else { continue }
                hasVideo = true
                var w = CGFloat(s.getWidth()?.doubleValue ?? 0), h = CGFloat(s.getHeight()?.doubleValue ?? 0)
                if let rotation = Self.rotation(props), abs(rotation) == 90 || abs(rotation) == 270 { swap(&w, &h) }
                display = CGSize(width: w, height: h)
                fps = Self.rate(s.getAverageFrameRate() ?? s.getRealFrameRate() ?? "")
                vRate = Double(s.getBitrate() ?? "") ?? 0
                vCodec = Self.codecTitle(s.getCodec() ?? "")
                let transfer = (props["color_transfer"] as? String) ?? ""
                hdr = transfer == "smpte2084" || transfer == "arib-std-b67"
            case "audio":
                let lang = (props["tags"] as? [String: Any])?["language"] as? String
                audio.append(.init(index: audio.count, codec: Self.codecTitle(s.getCodec() ?? ""),
                                   channels: (props["channels"] as? NSNumber)?.intValue ?? 0,
                                   sampleRate: Double(s.getSampleRate() ?? "") ?? 0,
                                   bitrate: Double(s.getBitrate() ?? "") ?? 0, language: lang))
            default: break
            }
        }
        guard hasVideo || !audio.isEmpty else { return nil }
        return MediaInfo(url: url, fileSize: size, duration: duration, hasVideo: hasVideo, displaySize: display, frameRate: fps,
                         videoBitrate: vRate, videoCodec: vCodec, isHDR: hdr, audioTracks: audio, needsFFmpeg: true)
    }

    static func rotation(_ props: [AnyHashable: Any]) -> Double? {
        if let tags = props["tags"] as? [String: Any], let r = tags["rotate"] as? String { return Double(r) }
        if let side = props["side_data_list"] as? [[String: Any]] {
            for d in side { if let r = d["rotation"] as? NSNumber { return r.doubleValue } }
        }
        return nil
    }

    /// "30000/1001" → 29.97
    static func rate(_ s: String) -> Double {
        let p = s.split(separator: "/").compactMap { Double($0) }
        if p.count == 2, p[1] > 0 { return p[0] / p[1] }
        return p.first ?? 0
    }

    static func codecTitle(_ c: String) -> String {
        let names = ["h264": "H.264", "hevc": "HEVC", "vp8": "VP8", "vp9": "VP9", "av1": "AV1", "mpeg4": "MPEG-4", "mpeg2video": "MPEG-2",
                     "msmpeg4v3": "DivX", "wmv2": "WMV", "wmv3": "WMV", "theora": "Theora", "flv1": "FLV", "prores": "ProRes",
                     "aac": "AAC", "mp3": "MP3", "opus": "Opus", "vorbis": "Vorbis", "flac": "FLAC", "alac": "ALAC", "ac3": "AC-3",
                     "eac3": "E-AC-3", "dts": "DTS", "wmav2": "WMA", "wmapro": "WMA Pro", "pcm_s16le": "PCM", "pcm_s24le": "PCM",
                     "amr_nb": "AMR", "truehd": "TrueHD", "ape": "Monkey's Audio"]
        return names[c] ?? c.uppercased()
    }
}

private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _id: Int?
    private var _cancelled = false
    var id: Int? {
        get { lock.lock(); defer { lock.unlock() }; return _id }
        set { lock.lock(); _id = newValue; lock.unlock() }
    }
    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }
}
