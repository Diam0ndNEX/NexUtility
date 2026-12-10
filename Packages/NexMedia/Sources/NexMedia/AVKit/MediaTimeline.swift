import Foundation
import CoreGraphics

/// A time range in seconds (Codable, for options and presets).
public struct ClipRange: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var start: Double
    public var end: Double
    public var id: String { "\(start)-\(end)" }
    public var duration: Double { max(0, end - start) }
    public init(start: Double, end: Double) { self.start = start; self.end = end }

    public func clamped(to total: Double) -> ClipRange {
        ClipRange(start: min(max(0, start), total), end: min(max(0, end), total))
    }
    func intersection(_ o: ClipRange) -> ClipRange? {
        let s = max(start, o.start), e = min(end, o.end)
        return e > s ? ClipRange(start: s, end: e) : nil
    }
}

/// Pure timeline math the editor uses (segments, speed, mute ranges). No AVFoundation, so it is easy to test.
public enum MediaTimeline {
    /// Cleans user segments: clamps to the clip, drops empty ones, sorts and merges overlaps.
    /// Empty input = the whole clip.
    public static func normalizedSegments(_ segments: [ClipRange], duration: Double, minimum: Double = 0.05) -> [ClipRange] {
        let cleaned = segments.map { $0.clamped(to: duration) }.filter { $0.duration >= minimum }.sorted { $0.start < $1.start }
        guard !cleaned.isEmpty else { return duration > 0 ? [ClipRange(start: 0, end: duration)] : [] }
        var out: [ClipRange] = []
        for r in cleaned {
            if let last = out.last, r.start <= last.end {
                out[out.count - 1].end = max(last.end, r.end)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Output length of the kept segments at `speed`.
    public static func outputDuration(_ segments: [ClipRange], speed: Double) -> Double {
        segments.reduce(0) { $0 + $1.duration } / max(speed, 0.01)
    }

    /// Maps ranges given in source time (e.g. sections to mute) onto the output timeline after cutting
    /// to `segments` and changing the speed.
    public static func mapToOutput(_ ranges: [ClipRange], segments: [ClipRange], speed: Double) -> [ClipRange] {
        var out: [ClipRange] = []
        var cursor = 0.0
        for seg in segments {
            for r in ranges {
                if let hit = r.intersection(seg) {
                    let s = (cursor + hit.start - seg.start) / speed
                    let e = (cursor + hit.end - seg.start) / speed
                    out.append(ClipRange(start: s, end: e))
                }
            }
            cursor += seg.duration
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Fixed-length split points: [0, n, 2n, ...) up to duration.
    public static func fixedChunks(duration: Double, length: Double) -> [ClipRange] {
        guard length > 0, duration > 0 else { return [] }
        var out: [ClipRange] = []
        var t = 0.0
        while t < duration - 0.01 {
            out.append(ClipRange(start: t, end: min(duration, t + length)))
            t += length
        }
        // A tiny last piece (under a second) joins the previous one.
        if out.count > 1, let last = out.last, last.duration < 1 {
            out.removeLast()
            out[out.count - 1].end = last.end
        }
        return out
    }
}

/// Geometry for the video tools: final render size and the per-clip transform.
public enum VideoGeometry {
    /// Rotation, flips and crop of the displayed picture, then scaled to fit `resolution`.
    public struct Plan: Equatable {
        public var renderSize: CGSize
    }

    /// Size after the user's extra rotation.
    public static func rotatedSize(_ size: CGSize, rotation: VideoRotation) -> CGSize {
        (rotation == .right || rotation == .left) ? CGSize(width: size.height, height: size.width) : size
    }

    /// Centered crop rectangle with the aspect ratio, inside a picture of `size`.
    public static func cropRect(_ size: CGSize, aspect: CropAspect) -> CGRect {
        guard let ratio = aspect.ratio, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        var w = size.width, h = size.height
        if w / h > ratio { w = h * ratio } else { h = w / ratio }
        w = even(w); h = even(h)
        return CGRect(x: ((size.width - w) / 2).rounded(.down), y: ((size.height - h) / 2).rounded(.down), width: w, height: h)
    }

    /// Scales `size` so its short side is at most `shortSide` (never upscales unless `allowUpscale`), even numbers.
    public static func fit(_ size: CGSize, shortSide: Int?, allowUpscale: Bool = false) -> CGSize {
        guard let shortSide, size.width > 0, size.height > 0 else { return CGSize(width: even(size.width), height: even(size.height)) }
        let current = min(size.width, size.height)
        var scale = CGFloat(shortSide) / current
        if !allowUpscale { scale = min(scale, 1) }
        return CGSize(width: even(size.width * scale), height: even(size.height * scale))
    }

    /// Custom size: width and height limits, keeping the aspect ratio.
    public static func fit(_ size: CGSize, maxWidth: Int, maxHeight: Int) -> CGSize {
        guard size.width > 0, size.height > 0, maxWidth > 0, maxHeight > 0 else { return size }
        let scale = min(CGFloat(maxWidth) / size.width, CGFloat(maxHeight) / size.height)
        return CGSize(width: even(size.width * scale), height: even(size.height * scale))
    }

    static func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }

    /// Moves a transformed rect of `size` back to the origin.
    static func normalized(_ t: CGAffineTransform, size: CGSize) -> CGAffineTransform {
        let r = CGRect(origin: .zero, size: size).applying(t)
        return t.concatenating(CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    /// Full transform from a track's natural frame to the render canvas.
    /// - preferred: the track's preferredTransform (how the camera held it)
    /// - fitInto: canvas size; the picture is scaled to fit and centered (letterboxed when the aspect differs).
    public static func transform(natural: CGSize, preferred: CGAffineTransform, rotation: VideoRotation,
                                 flipHorizontal: Bool, flipVertical: Bool, crop: CropAspect, fitInto canvas: CGSize) -> CGAffineTransform {
        var t = normalized(preferred, size: natural)
        var size = CGRect(origin: .zero, size: natural).applying(preferred).size
        size = CGSize(width: abs(size.width), height: abs(size.height))
        if rotation != .none {
            t = normalized(t.concatenating(CGAffineTransform(rotationAngle: CGFloat(rotation.rawValue) * .pi / 180)), size: natural)
            size = rotatedSize(size, rotation: rotation)
        }
        if flipHorizontal || flipVertical {
            t = normalized(t.concatenating(CGAffineTransform(scaleX: flipHorizontal ? -1 : 1, y: flipVertical ? -1 : 1)), size: natural)
        }
        let c = cropRect(size, aspect: crop)
        t = t.concatenating(CGAffineTransform(translationX: -c.minX, y: -c.minY))
        let scale = min(canvas.width / c.width, canvas.height / c.height)
        t = t.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let dx = (canvas.width - c.width * scale) / 2, dy = (canvas.height - c.height * scale) / 2
        return t.concatenating(CGAffineTransform(translationX: dx, y: dy))
    }

    /// Displayed size of the picture after rotation and crop (before scaling).
    public static func editedSize(display: CGSize, rotation: VideoRotation, crop: CropAspect) -> CGSize {
        cropRect(rotatedSize(display, rotation: rotation), aspect: crop).size
    }
}

/// Bitrate maths for the compressor: quality slider, target size and the size estimate.
public enum VideoBitrate {
    /// Bits per pixel per frame for quality 0...1 (H.264). HEVC needs about 62 % of it.
    public static func bitsPerPixel(quality: Double) -> Double {
        let q = min(max(quality, 0), 1)
        return 0.025 + q * q * 0.2
    }

    public static func forQuality(_ quality: Double, size: CGSize, fps: Double, codec: VideoCodec) -> Double {
        let bpp = bitsPerPixel(quality: quality) * codec.efficiency
        return max(150_000, Double(size.width * size.height) * max(fps, 1) * bpp)
    }

    /// Video bitrate that lands the whole file at `targetBytes` (container overhead and a safety margin included).
    public static func forTargetSize(_ targetBytes: Int64, duration: Double, audioBitrate: Double) -> Double {
        guard duration > 0 else { return 0 }
        let totalBits = Double(targetBytes) * 8 * 0.95      // 5 % headroom: encoders overshoot a little
        let overhead = 20_000.0                              // ~2.5 KB/s container overhead
        return max(0, totalBits / duration - audioBitrate - overhead)
    }

    /// The largest resolution step whose bits-per-pixel stays watchable at `bitrate`.
    public static func resolutionFor(bitrate: Double, source: CGSize, fps: Double, codec: VideoCodec, start: VideoResolution) -> VideoResolution {
        var res = start
        let minBPP = 0.045 * codec.efficiency
        while true {
            let size = VideoGeometry.fit(source, shortSide: res.shortSide)
            let bpp = bitrate / (Double(size.width * size.height) * max(fps, 1))
            if bpp >= minBPP { return res }
            guard let next = (res == .original ? VideoResolution.closest(toShortSide: Int(min(source.width, source.height))) : res.smaller),
                  next != res else { return res }
            res = next
        }
    }

    /// Estimated output bytes for a bitrate pair.
    public static func estimatedBytes(videoBitrate: Double, audioBitrate: Double, duration: Double) -> Int64 {
        Int64((videoBitrate + audioBitrate + 20_000) * duration / 8)
    }
}
