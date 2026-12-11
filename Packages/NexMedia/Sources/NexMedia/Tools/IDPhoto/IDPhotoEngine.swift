import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Vision
import NexCore

/// One rule check line.
public struct IDRuleResult: Identifiable, Sendable, Hashable {
    public enum Status: Sendable, Hashable { case pass, warn, fail }
    public var id: String { name }
    public let name: String
    public let status: Status
    public let hint: String
}

/// Where the face is in the source image (pixels, top-left origin).
public struct FaceGeometry: Sendable, Hashable {
    public var crownY: Double
    public var chinY: Double
    public var centerX: Double
    public var eyeY: Double
    public var faceWidth: Double
    public var roll: Double      // degrees
    public var yaw: Double       // degrees
    public var eyesOpen: Bool?
    public var faceCount: Int
    public var headHeight: Double { chinY - crownY }
}

/// Crop placement: scale and translation that put the head where the standard wants it.
public struct IDCropPlan: Sendable, Hashable {
    public let scale: Double
    /// Source point (top-left pixels) that lands at `target` in the output.
    public let anchor: CGPoint
    public let target: CGPoint
    public let outputSize: CGSize

    /// The output rectangle mapped back into source pixels (top-left origin).
    public var sourceRect: CGRect {
        CGRect(x: anchor.x - target.x / scale, y: anchor.y - target.y / scale,
               width: outputSize.width / scale, height: outputSize.height / scale)
    }

    public static func make(face: FaceGeometry, standard s: IDPhotoStandard, dpi: Double) -> IDCropPlan {
        let (w, h) = s.pixels(dpi: dpi)
        let headTarget = s.headTargetMM / 25.4 * dpi
        let scale = headTarget / max(face.headHeight, 1)
        let free = Double(h) - headTarget
        let crownOut = free * s.topShare
        return IDCropPlan(scale: scale, anchor: CGPoint(x: face.centerX, y: face.crownY),
                          target: CGPoint(x: Double(w) / 2, y: crownOut), outputSize: CGSize(width: w, height: h))
    }
}

public enum IDBackground: String, CaseIterable, Codable, Sendable, Identifiable {
    case white, lightGray, lightBlue, keep
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .white: "White"
        case .lightGray: "Light grey"
        case .lightBlue: "Light blue"
        case .keep: "Keep original"
        }
    }
    var rgb: RGB? {
        switch self {
        case .white: RGB(r: 1, g: 1, b: 1)
        case .lightGray: RGB(r: 0.9, g: 0.9, b: 0.9)
        case .lightBlue: RGB(r: 0.78, g: 0.87, b: 0.96)
        case .keep: nil
        }
    }
}

public enum IDPhotoEngine {
    /// Detects the face and (when possible) the person mask.
    public static func analyze(_ image: CGImage) throws -> (FaceGeometry, CIImage?) {
        let W = Double(image.width), H = Double(image.height)
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let landmarks = VNDetectFaceLandmarksRequest()
        try handler.perform([landmarks])
        let faces = (landmarks.results ?? []).sorted { $0.boundingBox.width * $0.boundingBox.height > $1.boundingBox.width * $1.boundingBox.height }
        guard let face = faces.first else { throw JobFailure("No face found. Use a front-facing photo with the whole head visible.") }

        let box = CGRect(x: face.boundingBox.minX * W, y: (1 - face.boundingBox.maxY) * H,
                         width: face.boundingBox.width * W, height: face.boundingBox.height * H)
        func point(_ p: CGPoint) -> CGPoint {
            // Landmark points are normalised to the face box, bottom-left origin.
            CGPoint(x: box.minX + p.x * box.width, y: box.maxY - p.y * box.height)
        }
        var chin = box.maxY
        if let contour = face.landmarks?.faceContour?.normalizedPoints, !contour.isEmpty {
            chin = contour.map { point($0).y }.max() ?? chin
        }
        var eyeY = box.minY + box.height * 0.38
        var centerX = box.midX
        var eyesOpen: Bool?
        if let l = face.landmarks?.leftEye?.normalizedPoints, let r = face.landmarks?.rightEye?.normalizedPoints, !l.isEmpty, !r.isEmpty {
            let lp = l.map(point), rp = r.map(point)
            let lc = CGPoint(x: lp.map(\.x).reduce(0, +) / Double(lp.count), y: lp.map(\.y).reduce(0, +) / Double(lp.count))
            let rc = CGPoint(x: rp.map(\.x).reduce(0, +) / Double(rp.count), y: rp.map(\.y).reduce(0, +) / Double(rp.count))
            eyeY = (lc.y + rc.y) / 2
            centerX = (lc.x + rc.x) / 2
            func openness(_ pts: [CGPoint]) -> Double {
                let w = (pts.map(\.x).max() ?? 0) - (pts.map(\.x).min() ?? 0)
                let h = (pts.map(\.y).max() ?? 0) - (pts.map(\.y).min() ?? 0)
                return w > 0 ? h / w : 0
            }
            eyesOpen = min(openness(lp), openness(rp)) > 0.17
        }
        let mask = personMask(handler: handler, image: image)
        // Crown: first masked row above the face centre; else estimated from the face box.
        var crown = box.minY - box.height * 0.42
        if let mask, let top = topOfMask(mask, columnX: centerX, around: box.width * 0.25, imageHeight: H, below: box.minY + box.height * 0.3) {
            crown = top
        }
        crown = max(0, min(crown, box.minY))
        let roll = (face.roll?.doubleValue ?? 0) * 180 / .pi
        let yaw = (face.yaw?.doubleValue ?? 0) * 180 / .pi
        return (FaceGeometry(crownY: crown, chinY: chin, centerX: centerX, eyeY: eyeY, faceWidth: box.width,
                             roll: roll, yaw: yaw, eyesOpen: eyesOpen, faceCount: faces.count), mask)
    }

    /// Person or foreground mask scaled to the image (white = person). nil when Vision can't make one.
    static func personMask(handler: VNImageRequestHandler, image: CGImage) -> CIImage? {
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let fg = VNGenerateForegroundInstanceMaskRequest()
        if (try? handler.perform([fg])) != nil, let obs = fg.results?.first,
           let buffer = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) {
            return scaled(CIImage(cvPixelBuffer: buffer), to: extent)
        }
        let person = VNGeneratePersonSegmentationRequest()
        person.qualityLevel = .accurate
        if (try? handler.perform([person])) != nil, let buffer = person.results?.first?.pixelBuffer {
            return scaled(CIImage(cvPixelBuffer: buffer), to: extent)
        }
        return nil
    }

    static func scaled(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let sx = extent.width / mask.extent.width, sy = extent.height / mask.extent.height
        return mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: extent)
    }

    /// Topmost row (top-left pixels) where the mask is set in a band around `columnX`.
    static func topOfMask(_ mask: CIImage, columnX: Double, around halfWidth: Double, imageHeight H: Double, below limit: Double) -> Double? {
        let band = CGRect(x: max(0, columnX - halfWidth), y: 0, width: halfWidth * 2, height: H).intersection(mask.extent)
        guard !band.isEmpty else { return nil }
        // Render the band as one column of averages, 1 px per row (downscaled for speed).
        let rows = min(Int(H), 1024)
        let scaleY = Double(rows) / H
        let column = mask.cropped(to: band)
            .transformed(by: CGAffineTransform(translationX: -band.minX, y: 0))
            .transformed(by: CGAffineTransform(scaleX: 8 / band.width, y: scaleY))
        guard let cg = CIKit.context.createCGImage(column, from: CGRect(x: 0, y: 0, width: 8, height: rows)) else { return nil }
        var buf = [UInt8](repeating: 0, count: 8 * rows)
        buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: 8, height: rows, bitsPerComponent: 8, bytesPerRow: 8,
                                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: rows))
        }
        // Bitmap row 0 is the top of the image.
        let limitRow = min(rows - 1, Int(limit * scaleY))
        for r in 0...max(limitRow, 0) {
            let row = buf[(r * 8)..<(r * 8 + 8)]
            if row.filter({ $0 > 128 }).count >= 3 { return Double(r) / scaleY }
        }
        return nil
    }

    public struct Options: Codable, Sendable, Hashable {
        public var standardID = "at"
        public var background: IDBackground = .white
        public var enhance = true
        public var sheet: PrintSheet = .photo10x15
        public var dpi = 300.0
        public init() {}
    }

    /// Renders the ID photo.
    public static func render(_ image: CGImage, face: FaceGeometry, mask: CIImage?, options o: Options) throws -> CGImage {
        let s = IDPhotoStandards.standard(id: o.standardID)
        let plan = IDCropPlan.make(face: face, standard: s, dpi: o.dpi)
        let H = Double(image.height)
        var src = CIImage(cgImage: image)
        if o.enhance {
            // Gentle automatic exposure and colour (no red-eye or cropping changes).
            for f in src.autoAdjustmentFilters(options: [.redEye: false, .features: []]) {
                f.setValue(src, forKey: kCIInputImageKey)
                if let out = f.outputImage { src = out }
            }
            let nr = CIFilter.noiseReduction()
            nr.inputImage = src; nr.noiseLevel = 0.015; nr.sharpness = 0.5
            src = (nr.outputImage ?? src).cropped(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let out = CGRect(origin: .zero, size: plan.outputSize)
        var person = src
        var background: CIImage
        if let rgb = o.background.rgb, let mask {
            background = CIImage(color: CIColor(red: rgb.r, green: rgb.g, blue: rgb.b)).cropped(to: out)
            // Soften the mask edge a little so hair doesn't look cut out.
            let softMask = mask.clampedToExtent().applyingGaussianBlur(sigma: max(1, Double(image.width) / 900)).cropped(to: mask.extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = src
            blend.backgroundImage = CIImage(color: CIColor(red: rgb.r, green: rgb.g, blue: rgb.b)).cropped(to: src.extent)
            blend.maskImage = softMask
            person = blend.outputImage ?? src
        } else {
            background = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: out)
            person = src.clampedToExtent()
        }
        // Map: source (top-left px) anchor → output target; CI is bottom-left.
        let anchorCI = CGPoint(x: plan.anchor.x, y: H - plan.anchor.y)
        let targetCI = CGPoint(x: plan.target.x, y: plan.outputSize.height - plan.target.y)
        let t = CGAffineTransform(translationX: -anchorCI.x, y: -anchorCI.y)
            .concatenating(CGAffineTransform(scaleX: plan.scale, y: plan.scale))
            .concatenating(CGAffineTransform(translationX: targetCI.x, y: targetCI.y))
        let placed = person.transformed(by: t).cropped(to: out)
        let composed = placed.composited(over: background)
        return try CIKit.render(composed)
    }

    /// Checks the photo against the standard's rules.
    public static func check(face: FaceGeometry, mask: CIImage?, image: CGImage, options o: Options) -> [IDRuleResult] {
        let s = IDPhotoStandards.standard(id: o.standardID)
        let plan = IDCropPlan.make(face: face, standard: s, dpi: o.dpi)
        var r: [IDRuleResult] = []
        r.append(face.faceCount == 1
                 ? IDRuleResult(name: "One face", status: .pass, hint: "Exactly one person in the photo.")
                 : IDRuleResult(name: "One face", status: .fail, hint: "\(face.faceCount) faces found. Only you may be in the picture."))
        let headMM = face.headHeight * plan.scale / o.dpi * 25.4
        r.append(IDRuleResult(name: "Head size", status: headMM >= s.headMinMM && headMM <= s.headMaxMM ? .pass : .fail,
                              hint: String(format: "Chin to crown %.1f mm (allowed %@–%@ mm).", headMM,
                                           IDPhotoStandard.mm(s.headMinMM), IDPhotoStandard.mm(s.headMaxMM))))
        let needed = plan.sourceRect
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let covered = bounds.contains(needed.insetBy(dx: 2, dy: 2))
        r.append(IDRuleResult(name: "Framing", status: covered ? .pass : (o.background == .keep ? .fail : .warn),
                              hint: covered ? "Head and shoulders fit the frame." : "The photo is cropped too tightly; step back so your shoulders and some space above your head are visible."))
        let resolution = plan.scale <= 1.3
        r.append(IDRuleResult(name: "Resolution", status: resolution ? .pass : (plan.scale <= 2 ? .warn : .fail),
                              hint: resolution ? "Enough pixels for a sharp \(Int(o.dpi)) dpi print." : "The face is small in this photo; prints may look soft. Move closer or use the main camera."))
        r.append(IDRuleResult(name: "Head straight", status: abs(face.roll) <= 5 ? .pass : .fail,
                              hint: abs(face.roll) <= 5 ? "Head is level." : String(format: "Head is tilted %.0f°. Keep it level.", face.roll)))
        r.append(IDRuleResult(name: "Facing camera", status: abs(face.yaw) <= 10 ? .pass : .fail,
                              hint: abs(face.yaw) <= 10 ? "Looking straight ahead." : "Face the camera directly."))
        if let open = face.eyesOpen {
            r.append(IDRuleResult(name: "Eyes open", status: open ? .pass : .fail, hint: open ? "Both eyes visible and open." : "Eyes look closed."))
        }
        let offset = abs(face.centerX / Double(image.width) - 0.5)
        r.append(IDRuleResult(name: "Centred", status: covered || offset < 0.15 ? .pass : .warn,
                              hint: "The crop centres your face between the eyes."))
        if o.background == .keep {
            let even = backgroundIsEven(image: image, mask: mask)
            r.append(IDRuleResult(name: "Even background", status: even ? .pass : .fail,
                                  hint: even ? "Background is plain." : "Background isn't plain. Choose White or Light grey to replace it."))
        } else {
            r.append(IDRuleResult(name: "Even background", status: mask == nil ? .warn : .pass,
                                  hint: mask == nil ? "The person couldn't be separated on this device; the original background is kept." : "Background replaced with \(o.background.title.lowercased())."))
        }
        let glare = eyeGlare(image: image, face: face)
        r.append(IDRuleResult(name: "No glare", status: glare ? .warn : .pass,
                              hint: glare ? "Bright reflections near the eyes (glasses?). Avoid glare or remove glasses." : "No reflections near the eyes."))
        return r
    }

    static func backgroundIsEven(image: CGImage, mask: CIImage?) -> Bool {
        // Sample the top corners, which are background in a correct ID photo.
        let sample = PixelSample(image, maxSide: 200)
        var lums: [Double] = []
        for (ux, uy) in [(0.05, 0.05), (0.95, 0.05), (0.1, 0.15), (0.9, 0.15), (0.05, 0.3), (0.95, 0.3)] {
            if let c = sample.color(atUnit: CGPoint(x: ux, y: uy), radius: 3) { lums.append(c.luminance) }
        }
        guard lums.count > 2 else { return false }
        return (lums.max()! - lums.min()!) < 0.12 && lums.min()! > 0.35
    }

    static func eyeGlare(image: CGImage, face: FaceGeometry) -> Bool {
        let sample = PixelSample(image, maxSide: 800)
        let W = Double(image.width), H = Double(image.height)
        var clipped = 0, total = 0
        let half = face.faceWidth * 0.35
        let top = face.eyeY - face.faceWidth * 0.08, bottom = face.eyeY + face.faceWidth * 0.08
        var y = top
        while y <= bottom {
            var x = face.centerX - half
            while x <= face.centerX + half {
                if let c = sample.color(atUnit: CGPoint(x: x / W, y: y / H), radius: 0) {
                    total += 1
                    if c.r > 0.97 && c.g > 0.97 && c.b > 0.97 { clipped += 1 }
                }
                x += max(1, face.faceWidth / 60)
            }
            y += max(1, face.faceWidth / 60)
        }
        return total > 0 && Double(clipped) / Double(total) > 0.03
    }

    /// Copies of the photo on a print sheet with thin cut marks.
    public static func sheet(_ photo: CGImage, standard s: IDPhotoStandard, sheet: PrintSheet, dpi: Double) throws -> CGImage? {
        guard sheet != .none else { return nil }
        let (cols, rows) = sheet.layout(for: s)
        guard cols > 0, rows > 0 else { return nil }
        let px = { (mm: Double) in mm / 25.4 * dpi }
        let (sw, sh) = sheet.sizeMM
        let W = Int(px(sw).rounded()), H = Int(px(sh).rounded())
        let pw = px(s.widthMM), ph = px(s.heightMM), gap = px(2)
        let gridW = Double(cols) * pw + Double(cols - 1) * gap
        let gridH = Double(rows) * ph + Double(rows - 1) * gap
        let x0 = (Double(W) - gridW) / 2, y0 = (Double(H) - gridH) / 2
        return try ImageOps.draw(width: W, height: H, background: CGColor(gray: 1, alpha: 1)) { ctx in
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: x0 + Double(c) * (pw + gap), y: y0 + Double(r) * (ph + gap), width: pw, height: ph)
                    ctx.draw(photo, in: rect)
                    // Cut marks just outside each corner.
                    ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
                    ctx.setLineWidth(max(1, dpi / 300))
                    let m = px(1.2)
                    for (cx, cy) in [(rect.minX, rect.minY), (rect.maxX, rect.minY), (rect.minX, rect.maxY), (rect.maxX, rect.maxY)] {
                        let dx = cx == rect.minX ? -1.0 : 1.0, dy = cy == rect.minY ? -1.0 : 1.0
                        ctx.strokeLineSegments(between: [CGPoint(x: cx + dx * 0.2 * m, y: cy), CGPoint(x: cx + dx * m, y: cy),
                                                         CGPoint(x: cx, y: cy + dy * 0.2 * m), CGPoint(x: cx, y: cy + dy * m)])
                    }
                }
            }
            // Caption at the bottom edge.
            let size = px(2.6)
            let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0.45, alpha: 1)]
            let text = "\(s.name) · \(s.sizeText) · print at 100% (\(Int(dpi)) dpi)"
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary))
            ctx.textPosition = CGPoint(x: px(4), y: px(1.5))
            CTLineDraw(line, ctx)
        }
    }
}
