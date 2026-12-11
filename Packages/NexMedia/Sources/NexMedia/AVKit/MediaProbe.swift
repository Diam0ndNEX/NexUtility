import Foundation
import AVFoundation
import CoreMedia

/// What NexUtility knows about a media file before it touches it.
public struct MediaInfo: Sendable, Equatable {
    public struct AudioTrackInfo: Sendable, Equatable, Identifiable {
        public var id: Int { index }
        public let index: Int
        public let codec: String
        public let channels: Int
        public let sampleRate: Double
        public let bitrate: Double
        public let language: String?
        public var title: String {
            var parts = ["Track \(index + 1)", codec]
            if channels > 0 { parts.append(channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) ch") }
            if let language, !language.isEmpty { parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language) }
            return parts.joined(separator: " · ")
        }
    }

    public let url: URL
    public let fileSize: Int64
    public let duration: Double
    public let hasVideo: Bool
    /// Display size (after the clip's rotation).
    public let displaySize: CGSize
    public let frameRate: Double
    public let videoBitrate: Double
    public let videoCodec: String?
    public let isHDR: Bool
    public let audioTracks: [AudioTrackInfo]
    /// True when only FFmpeg can read the file (MKV, WebM, OGG...): it is converted for Apple's frameworks first.
    public var needsFFmpeg = false
    /// True when the first audio track is AAC (can be copied into M4A without re-encoding).
    public var firstAudioIsAAC: Bool { audioTracks.first?.codec == "AAC" }

    public var resolutionText: String { hasVideo ? "\(Int(displaySize.width))×\(Int(displaySize.height))" : "" }
    public var summary: String {
        var parts: [String] = [MediaFormat.duration(duration)]
        if hasVideo {
            parts.append(resolutionText)
            if frameRate > 0 { parts.append(String(format: "%.4g fps", frameRate)) }
            if let videoCodec { parts.append(videoCodec) }
            if isHDR { parts.append("HDR") }
        } else if let a = audioTracks.first {
            parts.append(a.codec)
            if a.sampleRate > 0 { parts.append(String(format: "%.1f kHz", a.sampleRate / 1000)) }
        }
        parts.append(MediaFormat.bytes(fileSize))
        return parts.joined(separator: " · ")
    }
}

public enum MediaProbe {
    /// Reads duration, size, codecs and tracks. Throws a readable error for files AVFoundation can't open.
    public static func probe(_ url: URL) async throws -> MediaInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let playable = (try? await asset.load(.isReadable)) ?? false
        let hasTracks = playable ? !((try? await asset.load(.tracks)) ?? []).isEmpty : false
        guard playable, hasTracks, !MediaBridge.forceFFmpeg(url) else {
            if let info = MediaFFmpeg.probe(url) { return info }
            throw unsupported(url)
        }
        let duration = try await asset.load(.duration).seconds
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0

        var display = CGSize.zero, fps = 0.0, vRate = 0.0, vCodec: String?, hdr = false
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        if let v = videoTracks.first {
            let (natural, transform, nominal, rate, formats, traits) = try await v.load(
                .naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions, .mediaCharacteristics)
            let r = CGRect(origin: .zero, size: natural).applying(transform)
            display = CGSize(width: abs(r.width).rounded(), height: abs(r.height).rounded())
            fps = Double(nominal)
            vRate = Double(rate)
            vCodec = formats.first.map { codecName(CMFormatDescriptionGetMediaSubType($0)) }
            hdr = traits.contains(.containsHDRVideo)
        }
        var audio: [MediaInfo.AudioTrackInfo] = []
        for (i, t) in try await asset.loadTracks(withMediaType: .audio).enumerated() {
            let (formats, rate, lang) = try await t.load(.formatDescriptions, .estimatedDataRate, .languageCode)
            var channels = 0, sampleRate = 0.0, codec = "Audio"
            if let f = formats.first {
                codec = codecName(CMFormatDescriptionGetMediaSubType(f))
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                    channels = Int(asbd.mChannelsPerFrame)
                    sampleRate = asbd.mSampleRate
                }
            }
            audio.append(.init(index: i, codec: codec, channels: channels, sampleRate: sampleRate, bitrate: Double(rate), language: lang))
        }
        return MediaInfo(url: url, fileSize: size, duration: duration.isFinite ? duration : 0, hasVideo: !videoTracks.isEmpty,
                         displaySize: display, frameRate: fps, videoBitrate: vRate, videoCodec: vCodec, isHDR: hdr, audioTracks: audio)
    }

    static func unsupported(_ url: URL) -> Error {
        let ext = url.pathExtension.lowercased()
        return MediaError("\(url.lastPathComponent) can't be opened as audio or video\(ext.isEmpty ? "" : " (.\(ext))"). It may be damaged.")
    }

    /// Four-character codec code to a readable name.
    public static func codecName(_ code: FourCharCode) -> String {
        let fourCC = String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) })
        let names: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "muxa": "HEVC", "dvh1": "Dolby Vision",
            "dvhe": "Dolby Vision", "apcn": "ProRes", "apch": "ProRes", "apcs": "ProRes", "apco": "ProRes",
            "ap4h": "ProRes", "ap4x": "ProRes", "aprn": "ProRes RAW", "aprh": "ProRes RAW", "mp4v": "MPEG-4",
            "jpeg": "Motion JPEG", "av01": "AV1", "vp09": "VP9", "aac ": "AAC", "aach": "AAC", "aacp": "AAC",
            "aacl": "AAC", "aace": "AAC", "alac": "ALAC", "flac": "FLAC", ".mp3": "MP3", "lpcm": "PCM",
            "opus": "Opus", "ac-3": "AC-3", "ec-3": "E-AC-3", "ima4": "IMA4", "ulaw": "µ-law", "alaw": "A-law",
        ]
        return names[fourCC] ?? fourCC.trimmingCharacters(in: .whitespaces)
    }
}

/// A readable error for the result area.
public struct MediaError: LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Text formatting the media tools share.
public enum MediaFormat {
    /// 75.4 → "1:15", 3725 → "1:02:05". `precise` adds tenths.
    public static func duration(_ seconds: Double, precise: Bool = false) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let whole = Int(seconds)
        let h = whole / 3600, m = (whole % 3600) / 60, s = whole % 60
        var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if precise { out += String(format: ".%02d", Int((seconds - Double(whole)) * 100)) }
        return out
    }

    public static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    public static func bitrate(_ bps: Double) -> String {
        bps >= 1_000_000 ? String(format: "%.1f Mbps", bps / 1_000_000) : String(format: "%.0f kbps", bps / 1000)
    }
}
