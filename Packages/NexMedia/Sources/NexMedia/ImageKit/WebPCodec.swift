import Foundation
import CoreGraphics
import libwebp
import NexCore

/// WebP encoding through libwebp (ImageIO only decodes WebP on iOS).
public enum WebPCodec {
    /// RGBA8 (non-premultiplied) pixels of an image, sRGB.
    static func rgba(_ image: CGImage) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: ImageIOKit.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw JobFailure("Could not read the image pixels.") }
        // Un-premultiply: libwebp expects straight alpha.
        var i = 0
        while i < pixels.count {
            let a = pixels[i + 3]
            if a != 0 && a != 255 {
                let af = Double(a)
                pixels[i] = UInt8(min(255, (Double(pixels[i]) * 255 / af).rounded()))
                pixels[i + 1] = UInt8(min(255, (Double(pixels[i + 1]) * 255 / af).rounded()))
                pixels[i + 2] = UInt8(min(255, (Double(pixels[i + 2]) * 255 / af).rounded()))
            }
            i += 4
        }
        return (pixels, w, h)
    }

    public static func encode(_ image: CGImage, quality: Double, lossless: Bool) throws -> Data {
        let (pixels, w, h) = try rgba(image)
        guard w <= 16383, h <= 16383 else { throw JobFailure("WebP images can be at most 16383 pixels per side.") }
        var output: UnsafeMutablePointer<UInt8>?
        let size: Int = pixels.withUnsafeBufferPointer { buf in
            lossless
                ? Int(WebPEncodeLosslessRGBA(buf.baseAddress, Int32(w), Int32(h), Int32(w * 4), &output))
                : Int(WebPEncodeRGBA(buf.baseAddress, Int32(w), Int32(h), Int32(w * 4), Float(min(max(quality, 0), 1) * 100), &output))
        }
        guard size > 0, let out = output else { throw JobFailure("WebP encoding failed.") }
        defer { WebPFree(out) }
        return Data(bytes: out, count: size)
    }

    /// Animated WebP. All frames must have the same size.
    public static func encodeAnimation(_ frames: [CGImage], delays: [Double], loopCount: Int, quality: Double, lossless: Bool) throws -> Data {
        guard let first = frames.first else { throw JobFailure("No frames to write.") }
        let w = first.width, h = first.height
        var animOptions = WebPAnimEncoderOptions()
        guard WebPAnimEncoderOptionsInit(&animOptions) != 0 else { throw JobFailure("WebP encoder unavailable.") }
        animOptions.anim_params.loop_count = Int32(loopCount)
        guard let encoder = WebPAnimEncoderNew(Int32(w), Int32(h), &animOptions) else { throw JobFailure("WebP encoder unavailable.") }
        defer { WebPAnimEncoderDelete(encoder) }
        var config = WebPConfig()
        guard WebPConfigInit(&config) != 0 else { throw JobFailure("WebP encoder unavailable.") }
        config.lossless = lossless ? 1 : 0
        config.quality = Float(min(max(quality, 0), 1) * 100)
        var timestamp: Int32 = 0
        for (i, frame) in frames.enumerated() {
            let (pixels, fw, fh) = try rgba(frame)
            guard fw == w, fh == h else { throw JobFailure("All frames must have the same size.") }
            var picture = WebPPicture()
            guard WebPPictureInit(&picture) != 0 else { throw JobFailure("WebP encoder unavailable.") }
            picture.use_argb = 1
            picture.width = Int32(w)
            picture.height = Int32(h)
            let imported = pixels.withUnsafeBufferPointer { WebPPictureImportRGBA(&picture, $0.baseAddress, Int32(w * 4)) }
            guard imported != 0 else { WebPPictureFree(&picture); throw JobFailure("WebP encoding failed.") }
            let added = WebPAnimEncoderAdd(encoder, &picture, timestamp, &config)
            WebPPictureFree(&picture)
            guard added != 0 else { throw JobFailure("WebP encoding failed on frame \(i + 1).") }
            let delay = i < delays.count ? delays[i] : (delays.last ?? 0.1)
            timestamp += Int32((delay * 1000).rounded())
        }
        guard WebPAnimEncoderAdd(encoder, nil, timestamp, nil) != 0 else { throw JobFailure("WebP encoding failed.") }
        var data = WebPData()
        WebPDataInit(&data)
        guard WebPAnimEncoderAssemble(encoder, &data) != 0, let bytes = data.bytes else {
            throw JobFailure("WebP encoding failed.")
        }
        defer { WebPDataClear(&data) }
        return Data(bytes: bytes, count: data.size)
    }
}
