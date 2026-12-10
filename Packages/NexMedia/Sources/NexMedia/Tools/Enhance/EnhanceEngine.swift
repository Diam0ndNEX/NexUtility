import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import NexCore

/// Splits an image into overlapping fixed-size tiles, runs `body` on each and stitches the scaled results.
enum Tiler {
    struct Tile: Equatable {
        /// Part of the image this tile is responsible for (top-left origin, pixels).
        let inner: CGRect
        /// Inner rect plus overlap, clipped to the image; this is what the model sees.
        let padded: CGRect
    }

    static func tiles(width: Int, height: Int, tile: Int, overlap: Int) -> [Tile] {
        let step = max(1, tile - 2 * overlap)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var result: [Tile] = []
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let inner = CGRect(x: x, y: y, width: min(step, width - x), height: min(step, height - y))
                let padded = inner.insetBy(dx: -CGFloat(overlap), dy: -CGFloat(overlap)).intersection(bounds)
                result.append(Tile(inner: inner, padded: padded))
            }
        }
        return result
    }

    /// `body` gets a `tile`×`tile` image (edges repeated past the photo) and must return it scaled by `scale`.
    static func process(_ image: CGImage, tile: Int, overlap: Int, scale: Int,
                        progress: (Double) throws -> Void,
                        _ body: (CGImage) throws -> CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        let list = tiles(width: w, height: h, tile: tile, overlap: overlap)
        let source = CIImage(cgImage: image)
        return try ImageOps.draw(width: w * scale, height: h * scale, space: ImageIOKit.sRGB) { ctx in
            ctx.interpolationQuality = .high
            for (i, t) in list.enumerated() {
                try progress(Double(i) / Double(list.count))
                try autoreleasepool {
                    let pw = Int(t.padded.width), ph = Int(t.padded.height)
                    // CI uses a bottom-left origin: the padded rect's top-left is at y = h - maxY.
                    let ciRect = CGRect(x: t.padded.minX, y: CGFloat(h) - t.padded.maxY, width: CGFloat(pw), height: CGFloat(ph))
                    let piece = source.cropped(to: ciRect).transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
                    // Content at the top-left of the square; the rest repeats the edge pixels.
                    let square = piece.clampedToExtent()
                        .cropped(to: CGRect(x: 0, y: CGFloat(ph - tile), width: CGFloat(tile), height: CGFloat(tile)))
                        .transformed(by: CGAffineTransform(translationX: 0, y: CGFloat(tile - ph)))
                    let input = try CIKit.render(square)
                    let output = try body(input)
                    guard output.width == tile * scale, output.height == tile * scale else {
                        throw JobFailure("The model returned \(output.width) × \(output.height) instead of \(tile * scale) × \(tile * scale).")
                    }
                    let keep = CGRect(x: (t.inner.minX - t.padded.minX) * CGFloat(scale), y: (t.inner.minY - t.padded.minY) * CGFloat(scale),
                                      width: t.inner.width * CGFloat(scale), height: t.inner.height * CGFloat(scale))
                    guard let part = output.cropping(to: keep) else { throw JobFailure("Tile cropping failed.") }
                    ctx.draw(part, in: CGRect(x: t.inner.minX * CGFloat(scale), y: (CGFloat(h) - t.inner.maxY) * CGFloat(scale),
                                              width: keep.width, height: keep.height))
                }
            }
            try progress(1)
        }
    }
}

/// Moving pixels in and out of Core ML.
enum MLImageIO {
    /// RGBA8 bytes (sRGB, opaque).
    static func rgba(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: ImageIOKit.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw JobFailure("Could not read the image pixels.") }
        return bytes
    }

    static func image(rgba bytes: [UInt8], width w: Int, height h: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: ImageIOKit.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw JobFailure("Could not build the image.") }
        return img
    }

    /// Model input from an image: image features directly, multi-arrays as [1,3,H,W] RGB 0...1.
    static func feature(_ image: CGImage, for desc: MLFeatureDescription) throws -> MLFeatureValue {
        switch desc.type {
        case .image:
            guard let c = desc.imageConstraint else { throw JobFailure("The model has no image size.") }
            return try MLFeatureValue(cgImage: image, constraint: c, options: nil)
        case .multiArray:
            let w = image.width, h = image.height
            let px = try rgba(image)
            let type: MLMultiArrayDataType = desc.multiArrayConstraint?.dataType == .float16 ? .float16 : .float32
            let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: h), NSNumber(value: w)], dataType: type)
            let s = arr.strides.map(\.intValue)
            func fill<T: MLShapedArrayScalar>(_: T.Type, _ make: (Float) -> T) {
                arr.withUnsafeMutableBufferPointer(ofType: T.self) { p, _ in
                    for y in 0..<h {
                        for x in 0..<w {
                            let o = (y * w + x) * 4
                            for c in 0..<3 { p[c * s[1] + y * s[2] + x * s[3]] = make(Float(px[o + c]) / 255) }
                        }
                    }
                }
            }
            if type == .float16 { fill(Float16.self) { Float16($0) } } else { fill(Float.self) { $0 } }
            return MLFeatureValue(multiArray: arr)
        default:
            throw JobFailure("Unsupported model input.")
        }
    }

    /// The last three dimensions of a multi-array as contiguous floats (channels, height, width).
    static func planes(_ arr: MLMultiArray) throws -> (c: Int, h: Int, w: Int, data: [Float]) {
        let shape = arr.shape.map(\.intValue), strides = arr.strides.map(\.intValue)
        let n = shape.count
        guard n >= 3 else { throw JobFailure("Unexpected model output shape \(shape).") }
        let c = shape[n - 3], h = shape[n - 2], w = shape[n - 1]
        let sc = strides[n - 3], sh = strides[n - 2], sw = strides[n - 1]
        var out = [Float](repeating: 0, count: c * h * w)
        func copy<T: MLShapedArrayScalar>(_: T.Type, _ conv: (T) -> Float) {
            arr.withUnsafeBufferPointer(ofType: T.self) { p in
                out.withUnsafeMutableBufferPointer { o in
                    var i = 0
                    for ch in 0..<c {
                        for y in 0..<h {
                            let row = ch * sc + y * sh
                            for x in 0..<w { o[i] = conv(p[row + x * sw]); i += 1 }
                        }
                    }
                }
            }
        }
        switch arr.dataType {
        case .float32: copy(Float.self) { $0 }
        case .float16: copy(Float16.self) { Float($0) }
        case .double: copy(Double.self) { Float($0) }
        default: throw JobFailure("Unsupported model output type.")
        }
        return (c, h, w, out)
    }

    /// Model output to an image (image buffers, or [.., 3, H, W] arrays in 0...1).
    static func image(from value: MLFeatureValue) throws -> CGImage {
        if let buffer = value.imageBufferValue {
            return try CIKit.render(CIImage(cvPixelBuffer: buffer))
        }
        guard let arr = value.multiArrayValue else { throw JobFailure("The model returned no image.") }
        let p = try planes(arr)
        guard p.c >= 3 else { throw JobFailure("The model returned \(p.c) channels.") }
        let plane = p.w * p.h
        var bytes = [UInt8](repeating: 255, count: plane * 4)
        for i in 0..<plane {
            for c in 0..<3 { bytes[i * 4 + c] = UInt8(min(max(p.data[c * plane + i], 0), 1) * 255 + 0.5) }
        }
        return try image(rgba: bytes, width: p.w, height: p.h)
    }

    /// Runs one prediction; if the Neural Engine refuses the model, retries on CPU and GPU.
    static func predict(_ model: EnhanceModel, input: (MLFeatureDescription) throws -> MLFeatureValue) throws -> MLFeatureValue {
        func run(_ ml: MLModel) throws -> MLFeatureValue {
            guard let first = ml.modelDescription.inputDescriptionsByName.min(by: { $0.key < $1.key }),
                  let outName = ml.modelDescription.outputDescriptionsByName.keys.sorted().first
            else { throw JobFailure("The model has no inputs.") }
            let provider = try MLDictionaryFeatureProvider(dictionary: [first.key: try input(first.value)])
            let result = try ml.prediction(from: provider)
            guard let value = result.featureValue(for: outName) else { throw JobFailure("The model returned nothing.") }
            return value
        }
        do {
            return try run(try ModelCache.shared.model(model))
        } catch let error as JobFailure {
            throw error
        } catch {
            return try run(try ModelCache.shared.model(model, cpuOnly: true))
        }
    }

    /// The model's square input size (512 for both bundled conversions).
    static func inputSide(_ model: EnhanceModel) throws -> Int {
        let ml = try ModelCache.shared.model(model)
        guard let desc = ml.modelDescription.inputDescriptionsByName.min(by: { $0.key < $1.key })?.value else { return 512 }
        if let c = desc.imageConstraint { return c.pixelsWide }
        if let shape = desc.multiArrayConstraint?.shape, let last = shape.last?.intValue, last > 0 { return last }
        return 512
    }
}

/// CIE Lab (D65) helpers for colorizing.
enum LabColor {
    @inline(__always) static func decode(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
    @inline(__always) static func encode(_ c: Float) -> Float {
        let v = max(0, min(1, c))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
    }
    @inline(__always) static func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : t / 0.128418 + 4.0 / 29.0 }
    @inline(__always) static func finv(_ t: Float) -> Float { t > 6.0 / 29.0 ? t * t * t : 0.128418 * (t - 4.0 / 29.0) }

    /// Relative luminance of an sRGB pixel (0...1 inputs).
    @inline(__always) static func luminance(_ r: Float, _ g: Float, _ b: Float) -> Float {
        0.2126729 * decode(r) + 0.7151522 * decode(g) + 0.0721750 * decode(b)
    }
    @inline(__always) static func lightness(_ y: Float) -> Float { 116 * f(y) - 16 }

    static func toLab(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let lr = decode(r), lg = decode(g), lb = decode(b)
        let x = (0.4124564 * lr + 0.3575761 * lg + 0.1804375 * lb) / 0.95047
        let y = 0.2126729 * lr + 0.7151522 * lg + 0.0721750 * lb
        let z = (0.0193339 * lr + 0.1191920 * lg + 0.9503041 * lb) / 1.08883
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    /// Lab to sRGB 0...1.
    @inline(__always) static func toRGB(_ l: Float, _ a: Float, _ b: Float) -> (Float, Float, Float) {
        let fy = (l + 16) / 116
        let x = 0.95047 * finv(fy + a / 500), y = finv(fy), z = 1.08883 * finv(fy - b / 200)
        return (encode(3.2404542 * x - 1.5371385 * y - 0.4985314 * z),
                encode(-0.9692660 * x + 1.8760108 * y + 0.0415560 * z),
                encode(0.0556434 * x - 0.2040259 * y + 1.0572252 * z))
    }
}

/// The enhancement steps themselves.
enum Enhancer {
    static func clip(_ out: CIImage, to extent: CGRect) throws -> CGImage { try CIKit.render(out.cropped(to: extent)) }

    static func denoise(_ image: CGImage, strength s: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let f = CIFilter.noiseReduction()
        f.inputImage = ci
        f.noiseLevel = Float(0.01 + 0.07 * s)
        f.sharpness = Float(0.6 - 0.3 * s)
        var out = f.outputImage ?? ci
        if s > 0.6 { out = out.applyingFilter("CIMedianFilter") }
        return try clip(out, to: ci.extent)
    }

    static func sharpen(_ image: CGImage, strength s: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let lum = CIFilter.sharpenLuminance()
        lum.inputImage = ci
        lum.sharpness = Float(0.3 + 0.9 * s)
        lum.radius = Float(1.2 + 2.5 * s)
        let unsharp = CIFilter.unsharpMask()
        unsharp.inputImage = lum.outputImage ?? ci
        unsharp.radius = Float(2 + 4 * s)
        unsharp.intensity = Float(0.2 + 0.6 * s)
        return try clip(unsharp.outputImage ?? ci, to: ci.extent)
    }

    static func autoAdjust(_ ci: CIImage) -> CIImage {
        var out = ci
        for f in ci.autoAdjustmentFilters(options: [.redEye: false]) {
            f.setValue(out, forKey: kCIInputImageKey)
            out = f.outputImage ?? out
        }
        return out
    }

    static func autoEnhance(_ image: CGImage, strength s: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let adjusted = autoAdjust(ci)
        // Blend toward the automatic adjustments by strength.
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = ci
        mix.targetImage = adjusted
        mix.time = Float(min(1, 0.4 + s))
        return try sharpen(denoise(try clip(mix.outputImage ?? adjusted, to: ci.extent), strength: s * 0.4), strength: s * 0.4)
    }

    /// Mask of small specks and thin scratches: pixels that differ a lot from their median.
    static func dustMask(_ ci: CIImage, strength s: Double) -> CIImage {
        var median = ci
        for _ in 0..<2 { median = median.applyingFilter("CIMedianFilter") }
        let diff = CIFilter.differenceBlendMode()
        diff.inputImage = ci
        diff.backgroundImage = median
        let gray = CIFilter.maximumComponent()
        gray.inputImage = diff.outputImage
        let threshold = CIFilter.colorThreshold()
        threshold.inputImage = gray.outputImage
        threshold.threshold = Float(0.16 - 0.1 * s)
        let grow = CIFilter.morphologyMaximum()
        grow.inputImage = threshold.outputImage
        grow.radius = 1.5
        return (grow.outputImage ?? ci).cropped(to: ci.extent)
    }

    /// Old photo restore: remove dust and scratches, reduce grain, fix faded levels, sharpen.
    static func restore(_ image: CGImage, strength s: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        var median = ci
        for _ in 0..<3 { median = median.applyingFilter("CIMedianFilter") }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = median
        blend.backgroundImage = ci
        blend.maskImage = dustMask(ci, strength: s)
        let cleaned = try clip(blend.outputImage ?? ci, to: ci.extent)
        let quiet = try denoise(cleaned, strength: 0.3 + 0.5 * s)
        let levelled = try clip(autoAdjust(CIImage(cgImage: quiet)), to: ci.extent)
        return try sharpen(levelled, strength: 0.25 + 0.3 * s)
    }

    /// True when a photo has (almost) no colour.
    static func isGrayscale(_ image: CGImage) -> Bool {
        guard let small = try? ImageOps.resize(image, .longestSide(64)), let px = try? MLImageIO.rgba(small) else { return false }
        var chroma = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            chroma += Double(max(r, g, b) - min(r, g, b))
        }
        return chroma / Double(px.count / 4) < 12
    }

    /// DDColor: predicts Lab colour at 512×512, combined with the photo's own full-resolution lightness.
    static func colorize(_ image: CGImage, saturation: Double) throws -> CGImage {
        let side = try MLImageIO.inputSide(.colorizer)
        let w = image.width, h = image.height
        let small = try ImageOps.draw(width: side, height: side) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        // The model expects the gray version (Lab with a = b = 0) as RGB.
        var grayPx = try MLImageIO.rgba(small)
        for i in stride(from: 0, to: grayPx.count, by: 4) {
            let y = LabColor.luminance(Float(grayPx[i]) / 255, Float(grayPx[i + 1]) / 255, Float(grayPx[i + 2]) / 255)
            let v = UInt8(LabColor.encode(y) * 255 + 0.5)
            grayPx[i] = v; grayPx[i + 1] = v; grayPx[i + 2] = v
        }
        let gray = try MLImageIO.image(rgba: grayPx, width: side, height: side)
        let value = try MLImageIO.predict(.colorizer) { try MLImageIO.feature(gray, for: $0) }
        guard let arr = value.multiArrayValue else { throw JobFailure("The colorizer returned no colours.") }
        let ab = try MLImageIO.planes(arr)
        guard ab.c >= 2 else { throw JobFailure("The colorizer returned \(ab.c) channels.") }
        return try combine(image, ab: ab.data, abWidth: ab.w, abHeight: ab.h, saturation: Float(saturation))
    }

    /// Full-resolution lightness + upsampled ab.
    static func combine(_ image: CGImage, ab: [Float], abWidth aw: Int, abHeight ah: Int, saturation: Float) throws -> CGImage {
        let w = image.width, h = image.height
        var px = try MLImageIO.rgba(image)
        let plane = aw * ah
        let sx = Float(aw) / Float(w), sy = Float(ah) / Float(h)
        for y in 0..<h {
            let fy = max(0, min(Float(ah - 1), (Float(y) + 0.5) * sy - 0.5))
            let y0 = Int(fy), y1 = min(ah - 1, y0 + 1), ty = fy - Float(y0)
            for x in 0..<w {
                let fx = max(0, min(Float(aw - 1), (Float(x) + 0.5) * sx - 0.5))
                let x0 = Int(fx), x1 = min(aw - 1, x0 + 1), tx = fx - Float(x0)
                func sample(_ c: Int) -> Float {
                    let base = c * plane
                    let top = ab[base + y0 * aw + x0] * (1 - tx) + ab[base + y0 * aw + x1] * tx
                    let bottom = ab[base + y1 * aw + x0] * (1 - tx) + ab[base + y1 * aw + x1] * tx
                    return top * (1 - ty) + bottom * ty
                }
                let o = (y * w + x) * 4
                let l = LabColor.lightness(LabColor.luminance(Float(px[o]) / 255, Float(px[o + 1]) / 255, Float(px[o + 2]) / 255))
                let (r, g, b) = LabColor.toRGB(l, sample(0) * saturation, sample(1) * saturation)
                px[o] = UInt8(r * 255 + 0.5); px[o + 1] = UInt8(g * 255 + 0.5); px[o + 2] = UInt8(b * 255 + 0.5)
            }
        }
        return try MLImageIO.image(rgba: px, width: w, height: h)
    }

    /// Lanczos resampling plus a light sharpen (no model).
    static func standardUpscale(_ image: CGImage, to size: CGSize) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = ci
        f.scale = Float(size.height / ci.extent.height)
        f.aspectRatio = Float((size.width / ci.extent.width) / (size.height / ci.extent.height))
        let scaled = (f.outputImage ?? ci).clampedToExtent().cropped(to: CGRect(origin: .zero, size: size))
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = scaled
        sharp.radius = 2
        sharp.intensity = 0.35
        return try clip(sharp.outputImage ?? scaled, to: CGRect(origin: .zero, size: size))
    }

    /// Real-ESRGAN ×4 in tiles.
    static func aiUpscale(_ image: CGImage, progress: (Double) throws -> Void) throws -> CGImage {
        let side = try MLImageIO.inputSide(.upscaler)
        return try Tiler.process(image, tile: side, overlap: 16, scale: 4, progress: progress) { tile in
            let value = try MLImageIO.predict(.upscaler) { try MLImageIO.feature(tile, for: $0) }
            return try MLImageIO.image(from: value)
        }
    }
}
