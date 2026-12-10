import Foundation
import CoreGraphics
import CoreText
import NexCore

/// Nine anchor positions.
public enum GridPosition: String, CaseIterable, Codable, Sendable, Identifiable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    public var id: String { rawValue }
    /// 0, 0.5 or 1 across and down (top-left origin).
    var unit: (x: Double, y: Double) {
        switch self {
        case .topLeft: (0, 0)
        case .top: (0.5, 0)
        case .topRight: (1, 0)
        case .left: (0, 0.5)
        case .center: (0.5, 0.5)
        case .right: (1, 0.5)
        case .bottomLeft: (0, 1)
        case .bottom: (0.5, 1)
        case .bottomRight: (1, 1)
        }
    }
    var symbol: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .top: "arrow.up"
        case .topRight: "arrow.up.right"
        case .left: "arrow.left"
        case .center: "circle.fill"
        case .right: "arrow.right"
        case .bottomLeft: "arrow.down.left"
        case .bottom: "arrow.down"
        case .bottomRight: "arrow.down.right"
        }
    }
}

/// Text or logo watermark over many images.
public struct WatermarkOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var text = "© NexUtility"
        /// Absolute path of a logo image (PNG with transparency works best); nil = text only.
        public var logoPath: String?
        /// Text height as a percentage of the image's shorter side.
        public var sizePercent = 5.0
        public var logoPercent = 20.0
        public var color = "#FFFFFF"
        public var opacity = 0.6
        public var bold = true
        public var shadow = true
        public var position: GridPosition = .bottomRight
        public var marginPercent = 3.0
        public var rotation = 0.0
        public var tile = false
        public var tileGapPercent = 12.0
        public var metadata: MetadataPolicy = .keep
        public var quality = 0.92
        public init() {}
    }

    public let items: [ImageItem]
    public let outputFolder: URL?
    public var toolID: String { WatermarkTool.id }
    public init(items: [ImageItem], outputFolder: URL? = nil) { self.items = items; self.outputFolder = outputFolder }

    public func run(options: Options, context: JobContext) async throws -> [ImageResult] {
        guard !items.isEmpty else { throw JobFailure("Choose at least one image.") }
        guard !options.text.trimmingCharacters(in: .whitespaces).isEmpty || options.logoPath != nil else {
            throw JobFailure("Type a watermark text or choose a logo.")
        }
        let logo: CGImage? = try options.logoPath.map { try ImageIOKit.image(url: URL(fileURLWithPath: $0), maxPixel: 2048) }
        let folder = outputFolder ?? MediaOutput.folder("Watermarked")
        var results: [ImageResult] = []
        for (i, item) in items.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(items.count), item.displayName)
            let r: ImageResult = try autoreleasepool {
                let image = try item.load()
                let marked = try Self.apply(to: image, options: options, logo: logo)
                let format: ImageFormat = {
                    if item.page == nil, let f = ImageFormat(url: item.url), f.isWritable, f != .gif, f != .pdf { return f }
                    return .jpeg
                }()
                let meta = format.supportsMetadata ? ImageMetadata.carried(item.properties(), policy: options.metadata) : [:]
                let data = try ImageIOKit.encode(format.supportsAlpha ? marked : try ImageOps.flatten(marked, background: CGColor(gray: 1, alpha: 1)),
                                                 as: format, options: .init(quality: options.quality, metadata: meta))
                let temp = context.workspace.appendingPathComponent(UUID().uuidString)
                try data.write(to: temp)
                let out = try MediaOutput.withAccess(folder) {
                    try context.commit(temp, to: folder, name: "\(item.displayName) watermarked.\(format.fileExtension)")
                }
                return ImageResult(sourceName: item.displayName, output: out, inputBytes: MediaOutput.fileSize(item.url),
                                   outputBytes: Int64(data.count), width: marked.width, height: marked.height)
            }
            results.append(r)
        }
        return results
    }

    /// Draws the watermark onto a copy of `image`.
    public static func apply(to image: CGImage, options o: Options, logo: CGImage?) throws -> CGImage {
        let W = Double(image.width), H = Double(image.height)
        let short = min(W, H)
        let alpha = min(max(o.opacity, 0.02), 1)
        // The mark: text line, logo, or logo above text.
        let fontSize = max(6, short * o.sizePercent / 100)
        let text = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let line: CTLine? = text.isEmpty ? nil : {
            let font = CTFontCreateUIFontForLanguage(o.bold ? .emphasizedSystem : .system, fontSize, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
            let rgb = RGB(hex: o.color) ?? RGB(r: 1, g: 1, b: 1)
            let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                          kCTForegroundColorAttributeName: CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)]
            return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary))
        }()
        var textSize = CGSize.zero
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        if let line {
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            textSize = CGSize(width: width, height: ascent + descent)
        }
        var logoSize = CGSize.zero
        if let logo {
            let lw = short * o.logoPercent / 100
            logoSize = CGSize(width: lw, height: lw * Double(logo.height) / Double(max(logo.width, 1)))
        }
        let gap = (line != nil && logo != nil) ? fontSize * 0.4 : 0
        let mark = CGSize(width: max(textSize.width, logoSize.width), height: textSize.height + logoSize.height + gap)

        return try ImageOps.draw(width: image.width, height: image.height, space: ImageOps.workingSpace(for: image)) { ctx in
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
            ctx.setAlpha(alpha)
            if o.shadow {
                ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.06), blur: fontSize * 0.25,
                              color: CGColor(gray: 0, alpha: 0.6))
            }
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            // Draws the mark centred on the origin.
            func drawMark() {
                var y = -mark.height / 2
                if let line {
                    ctx.textPosition = CGPoint(x: -textSize.width / 2, y: y + descent)
                    CTLineDraw(line, ctx)
                    y += textSize.height + gap
                }
                if let logo {
                    ctx.draw(logo, in: CGRect(x: -logoSize.width / 2, y: y, width: logoSize.width, height: logoSize.height))
                }
            }
            let angle = -o.rotation * .pi / 180
            if o.tile {
                let stepX = mark.width + short * o.tileGapPercent / 100
                let stepY = mark.height + short * o.tileGapPercent / 100
                let reach = (W * W + H * H).squareRoot()
                ctx.translateBy(x: W / 2, y: H / 2)
                ctx.rotate(by: angle)
                var row = 0
                var y = -reach / 2
                while y <= reach / 2 {
                    var x = -reach / 2 + (row % 2 == 0 ? 0 : stepX / 2)
                    while x <= reach / 2 {
                        ctx.saveGState()
                        ctx.translateBy(x: x, y: y)
                        drawMark()
                        ctx.restoreGState()
                        x += stepX
                    }
                    y += stepY
                    row += 1
                }
            } else {
                let margin = short * o.marginPercent / 100
                // Bounding box of the rotated mark, so corners stay inside the image.
                let c = abs(cos(angle)), s = abs(sin(angle))
                let bw = mark.width * c + mark.height * s, bh = mark.width * s + mark.height * c
                let u = o.position.unit
                let cx = margin + bw / 2 + (W - 2 * margin - bw) * u.x
                let cyTop = margin + bh / 2 + (H - 2 * margin - bh) * u.y
                ctx.translateBy(x: cx, y: H - cyTop)
                ctx.rotate(by: angle)
                drawMark()
            }
            ctx.endTransparencyLayer()
        }
    }
}
