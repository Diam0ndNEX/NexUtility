import Foundation
import AVFoundation

// Formats and option enums the video and audio tools share. Plain Codable values: they are saved in
// presets and History, so never rename a raw value.

/// Output container for video.
public enum VideoContainer: String, CaseIterable, Codable, Sendable, Identifiable {
    case mp4, mov, m4v, mkv, webm
    public var id: String { rawValue }
    public var title: String { self == .webm ? "WebM (VP9)" : rawValue.uppercased() }
    /// The file type AVFoundation writes (MKV and WebM are made from a MOV by FFmpeg).
    public var fileType: AVFileType {
        switch self {
        case .mp4: .mp4
        case .mov, .mkv, .webm: .mov
        case .m4v: .m4v
        }
    }
    /// Written by FFmpeg at the end.
    public var needsFFmpeg: Bool { self == .mkv || self == .webm }
    public var fileExtension: String { rawValue }
}

/// Output video codec. ProRes only fits in MOV.
public enum VideoCodec: String, CaseIterable, Codable, Sendable, Identifiable {
    case h264, hevc, proRes422, proRes422Proxy
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC (H.265)"
        case .proRes422: "ProRes 422"
        case .proRes422Proxy: "ProRes 422 Proxy"
        }
    }
    public var avCodec: AVVideoCodecType {
        switch self {
        case .h264: .h264
        case .hevc: .hevc
        case .proRes422: .proRes422
        case .proRes422Proxy: .proRes422Proxy
        }
    }
    public var isProRes: Bool { self == .proRes422 || self == .proRes422Proxy }
    /// How many bits HEVC saves compared to H.264 for the same look (rule of thumb used by the estimate).
    var efficiency: Double {
        switch self {
        case .h264: 1
        case .hevc: 0.62
        case .proRes422, .proRes422Proxy: 1
        }
    }
}

/// Output resolution. `.original` keeps the source size; others limit the short side (so portrait works too).
public enum VideoResolution: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, uhd4k, p1440, p1080, p720, p540, p480, p360, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .original: "Original"
        case .uhd4k: "4K (2160p)"
        case .p1440: "1440p"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p540: "540p"
        case .p480: "480p"
        case .p360: "360p"
        case .custom: "Custom"
        }
    }
    /// Short side in pixels.
    public var shortSide: Int? {
        switch self {
        case .original, .custom: nil
        case .uhd4k: 2160
        case .p1440: 1440
        case .p1080: 1080
        case .p720: 720
        case .p540: 540
        case .p480: 480
        case .p360: 360
        }
    }
    /// The next smaller step (used when a target size needs a lower resolution).
    var smaller: VideoResolution? {
        switch self {
        case .uhd4k: .p1440
        case .p1440: .p1080
        case .p1080: .p720
        case .p720: .p540
        case .p540: .p480
        case .p480: .p360
        default: nil
        }
    }
    static func closest(toShortSide s: Int) -> VideoResolution {
        let steps: [VideoResolution] = [.uhd4k, .p1440, .p1080, .p720, .p540, .p480, .p360]
        return steps.first { ($0.shortSide ?? 0) <= s } ?? .p360
    }
}

/// Frame rate cap.
public enum FrameRate: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, fps60, fps30, fps25, fps24, fps15
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .original: "Original"
        case .fps60: "60 fps"
        case .fps30: "30 fps"
        case .fps25: "25 fps"
        case .fps24: "24 fps"
        case .fps15: "15 fps"
        }
    }
    public var value: Double? {
        switch self {
        case .original: nil
        case .fps60: 60
        case .fps30: 30
        case .fps25: 25
        case .fps24: 24
        case .fps15: 15
        }
    }
}

/// Rotation applied on top of the clip's own orientation.
public enum VideoRotation: Int, CaseIterable, Codable, Sendable, Identifiable {
    case none = 0, right = 90, upsideDown = 180, left = 270
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .none: "None"
        case .right: "90° right"
        case .upsideDown: "180°"
        case .left: "90° left"
        }
    }
}

/// Crop to an aspect ratio (centered).
public enum CropAspect: String, CaseIterable, Codable, Sendable, Identifiable {
    case none, landscape16x9, portrait9x16, square, portrait4x5, landscape4x3, cinema21x9
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "No crop"
        case .landscape16x9: "16:9"
        case .portrait9x16: "9:16"
        case .square: "1:1"
        case .portrait4x5: "4:5"
        case .landscape4x3: "4:3"
        case .cinema21x9: "21:9"
        }
    }
    /// width / height
    public var ratio: Double? {
        switch self {
        case .none: nil
        case .landscape16x9: 16.0 / 9
        case .portrait9x16: 9.0 / 16
        case .square: 1
        case .portrait4x5: 4.0 / 5
        case .landscape4x3: 4.0 / 3
        case .cinema21x9: 21.0 / 9
        }
    }
}

/// What happens to HDR (Dolby Vision / HLG / HDR10) sources.
public enum HDRMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case keep, toSDR
    public var id: String { rawValue }
    public var title: String { self == .keep ? "Keep HDR" : "Convert to SDR" }
}

/// How the video bitrate is chosen.
public enum VideoSizeMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case quality, bitrate, targetSize
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .quality: "Quality"
        case .bitrate: "Bitrate"
        case .targetSize: "Target size"
        }
    }
}

/// Audio formats NexUtility can write with Apple's encoders.
public enum AudioFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case m4a, mp3, alac, flac, wav, aiff, caf, ogg, opus, m4r
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .m4a: "M4A (AAC)"
        case .alac: "Apple Lossless (ALAC)"
        case .flac: "FLAC"
        case .wav: "WAV"
        case .aiff: "AIFF"
        case .caf: "CAF (PCM)"
        case .m4r: "Ringtone (M4R)"
        case .mp3: "MP3"
        case .ogg: "OGG Vorbis"
        case .opus: "Opus"
        }
    }
    /// Encoded by FFmpeg from an intermediate WAV.
    public var needsFFmpeg: Bool { self == .mp3 || self == .ogg || self == .opus }
    public var fileExtension: String {
        switch self {
        case .m4a, .alac: "m4a"
        case .flac: "flac"
        case .wav: "wav"
        case .aiff: "aiff"
        case .caf: "caf"
        case .m4r: "m4r"
        case .mp3: "mp3"
        case .ogg: "ogg"
        case .opus: "opus"
        }
    }
    public var isLossy: Bool { self == .m4a || self == .m4r || needsFFmpeg }
    public var isLossless: Bool { !isLossy }
    /// Formats whose tags NexUtility writes (MP4 atoms or FLAC Vorbis comments).
    public var supportsTags: Bool { self == .m4a || self == .alac || self == .m4r || self == .flac || needsFFmpeg }
    var formatID: AudioFormatID {
        switch self {
        case .m4a, .m4r: kAudioFormatMPEG4AAC
        case .alac: kAudioFormatAppleLossless
        case .flac: kAudioFormatFLAC
        case .wav, .aiff, .caf, .mp3, .ogg, .opus: kAudioFormatLinearPCM
        }
    }
}

public enum AudioBitrateMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case vbr, cbr
    public var id: String { rawValue }
    public var title: String { self == .vbr ? "Variable (VBR)" : "Constant (CBR)" }
}

/// Channel layout of the output.
public enum AudioChannels: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, mono, stereo
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var count: Int? {
        switch self {
        case .original: nil
        case .mono: 1
        case .stereo: 2
        }
    }
}

/// Sample rates offered (0 = keep).
public enum AudioSampleRate: Int, CaseIterable, Codable, Sendable, Identifiable {
    case original = 0, hz22050 = 22050, hz32000 = 32000, hz44100 = 44100, hz48000 = 48000, hz96000 = 96000
    public var id: Int { rawValue }
    public var title: String { self == .original ? "Original" : String(format: "%.1f kHz", Double(rawValue) / 1000).replacingOccurrences(of: ".0 ", with: " ") }
}

/// PCM bit depth for WAV/AIFF/CAF/FLAC/ALAC.
public enum AudioBitDepth: Int, CaseIterable, Codable, Sendable, Identifiable {
    case b16 = 16, b24 = 24, b32 = 32
    public var id: Int { rawValue }
    public var title: String { self == .b32 ? "32-bit float" : "\(rawValue)-bit" }
}

/// Image format for frame grabs.
public enum FrameImageFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case jpeg, png, heic
    public var id: String { rawValue }
    public var title: String { rawValue.uppercased() }
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    var utType: CFString {
        switch self {
        case .jpeg: "public.jpeg" as CFString
        case .png: "public.png" as CFString
        case .heic: "public.heic" as CFString
        }
    }
}
