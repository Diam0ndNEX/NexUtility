import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Saves frames of a video as images.
enum FrameGrabber {
    static func generator(for asset: AVAsset, exact: Bool, maxSize: CGSize = .zero) -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = maxSize
        if exact {
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
        }
        return g
    }

    /// Writes a CGImage to `url` as JPEG/PNG/HEIC.
    static func write(_ image: CGImage, to url: URL, format: FrameImageFormat, quality: Double = 0.9) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utType, 1, nil) else {
            throw MediaError("Can't create \(format.title) files on this device.")
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw MediaError("Saving the frame failed.") }
    }

    /// Times for "every N seconds" (or N per second) between start and end.
    static func times(start: Double, end: Double, interval: Double, limit: Int = 10_000) -> [Double] {
        guard interval > 0, end > start else { return [start] }
        var out: [Double] = []
        var t = start
        while t <= end + 0.0001, out.count < limit {
            out.append(t)
            t += interval
        }
        return out
    }
}
