import Foundation
import AVFoundation
import UIKit

/// First-frame preview of a video file.
enum VideoThumbnail {
    static func image(_ url: URL, maxPixel: Int) async -> UIImage? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let result = try? await gen.image(at: .zero) else { return nil }
        return UIImage(cgImage: result.image)
    }
}
