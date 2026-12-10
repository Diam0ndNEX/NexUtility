import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import NexCore

/// Core Image helpers with one shared GPU context.
public enum CIKit {
    public static let context: CIContext = CIContext(options: [.cacheIntermediates: false, .name: "NexMedia"])

    /// Renders a CIImage (its extent) to an 8-bit CGImage in `space`.
    public static func render(_ image: CIImage, space: CGColorSpace = ImageIOKit.sRGB) throws -> CGImage {
        let extent = image.extent.integral
        guard !extent.isInfinite, extent.width > 0, extent.height > 0,
              let cg = context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: space) else {
            throw JobFailure("Image processing failed.")
        }
        return cg
    }

    /// Unsharp mask scaled to the image size (used after downscaling and by Enhance).
    public static func sharpen(_ image: CGImage, amount: Double = 0.5, radius: Double? = nil) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let f = CIFilter.unsharpMask()
        f.inputImage = ci
        f.radius = Float(radius ?? max(0.8, Double(max(image.width, image.height)) / 1500))
        f.intensity = Float(amount)
        guard let out = f.outputImage?.cropped(to: ci.extent) else { return image }
        return try render(out, space: ImageOps.workingSpace(for: image))
    }

    /// Gaussian blur of a region with edges clamped so it doesn't fade to transparent.
    public static func blurred(_ image: CIImage, radius: Double) -> CIImage {
        image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent)
    }

    /// Pixelate with square blocks of `block` pixels.
    public static func pixelated(_ image: CIImage, block: Double) -> CIImage {
        let f = CIFilter.pixellate()
        f.inputImage = image.clampedToExtent()
        f.scale = Float(max(block, 2))
        f.center = CGPoint(x: image.extent.minX, y: image.extent.minY)
        return (f.outputImage ?? image).cropped(to: image.extent)
    }
}
