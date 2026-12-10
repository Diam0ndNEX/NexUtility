import Foundation
import CoreGraphics
import NexCore

/// Joins images vertically, horizontally or in a grid. Vertical mode can remove the overlap of
/// scrolling screenshots (and their repeated status and tab bars).
public struct ImageStitchOperation: ToolOperation {
    public enum Layout: String, CaseIterable, Codable, Sendable, Identifiable {
        case vertical, horizontal, grid
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
    }

    public struct Options: Codable, Sendable, Hashable {
        public var layout: Layout = .vertical
        public var columns = 2
        public var spacing = 0
        public var padding = 0
        public var cornerRadius = 0
        public var background = "#000000"
        /// Scale every image to the same width (vertical) or height (horizontal).
        public var matchSize = true
        /// Vertical only: detect and remove overlapping parts of scrolling screenshots.
        public var removeOverlap = true
        public var fillCells = false
        public var format: ImageFormat = .png
        public var quality = 0.9
        public init() {}
    }

    public let urls: [URL]
    public let outputFolder: URL?
    /// Preview mode: decode small and don't write files.
    public var previewMaxPixel: Int?
    public var toolID: String { ImageStitchTool.id }

    public init(urls: [URL], outputFolder: URL? = nil, previewMaxPixel: Int? = nil) {
        self.urls = urls; self.outputFolder = outputFolder; self.previewMaxPixel = previewMaxPixel
    }

    public struct Output: Sendable {
        public var image: CGImage
        public var result: ImageResult?
        /// Overlaps found between neighbours (vertical mode), in source pixels.
        public var overlaps: [Int]
    }

    public func run(options: Options, context: JobContext) async throws -> Output {
        guard urls.count >= 2 else { throw JobFailure("Choose at least two images.") }
        var images: [CGImage] = []
        for (i, url) in urls.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(urls.count) * 0.5, "Reading \(url.lastPathComponent)")
            let item = ImageItem.expand([url]).first ?? ImageItem(url: url, page: nil)
            images.append(try item.load(maxPixel: previewMaxPixel))
        }
        context.report(0.55, "Stitching")
        let (image, overlaps) = try Self.stitch(images, options: options)
        guard previewMaxPixel == nil else { return Output(image: image, result: nil, overlaps: overlaps) }

        context.report(0.8, "Saving")
        let data = try ImageIOKit.encode(image, as: options.format, options: .init(quality: options.quality))
        let folder = outputFolder ?? MediaOutput.folder("Stitched")
        let temp = context.workspace.appendingPathComponent("stitch.\(options.format.fileExtension)")
        try data.write(to: temp, options: .atomic)
        let name = "Stitched \(urls.count) images.\(options.format.fileExtension)"
        let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: name) }
        let inBytes = urls.reduce(Int64(0)) { $0 + MediaOutput.fileSize($1) }
        return Output(image: image, result: ImageResult(sourceName: "\(urls.count) images", output: out, inputBytes: inBytes,
                                                        outputBytes: Int64(data.count), width: image.width, height: image.height),
                      overlaps: overlaps)
    }

    /// The whole layout, testable without files.
    public static func stitch(_ input: [CGImage], options o: Options) throws -> (CGImage, [Int]) {
        guard !input.isEmpty else { throw JobFailure("No images.") }
        var images = input
        if o.matchSize && o.layout != .grid {
            let target = o.layout == .vertical ? input.map(\.width).max()! : input.map(\.height).max()!
            images = try input.map { img in
                let current = o.layout == .vertical ? img.width : img.height
                guard current != target else { return img }
                return try ImageOps.resize(img, o.layout == .vertical ? .width(target) : .height(target), allowUpscale: true)
            }
        }
        var overlaps: [Int] = []
        if o.layout == .vertical && o.removeOverlap {
            // Crop each pair at the detected seam: keep the top image down to the seam and the next from the seam.
            var pieces: [CGImage] = []
            var current = images[0]
            for next in images.dropFirst() {
                if current.width == next.width,
                   let seam = OverlapFinder.find(top: OverlapFinder.signatures(current), bottom: OverlapFinder.signatures(next)) {
                    let topPart = current.cropping(to: CGRect(x: 0, y: 0, width: current.width, height: seam.cutTop))
                    let rest = next.cropping(to: CGRect(x: 0, y: seam.startBottom, width: next.width, height: next.height - seam.startBottom))
                    if let topPart, let rest {
                        overlaps.append(seam.overlap(topHeight: current.height))
                        pieces.append(topPart)
                        current = rest
                        continue
                    }
                }
                overlaps.append(0)
                pieces.append(current)
                current = next
            }
            pieces.append(current)
            let merged = overlaps.contains { $0 > 0 }
            // Joined screenshots read as one picture: no spacing between seamed pieces.
            return (try draw(pieces, options: o, spacingOverride: merged ? 0 : nil), overlaps)
        }
        return (try draw(images, options: o, spacingOverride: nil), overlaps)
    }

    static func draw(_ images: [CGImage], options o: Options, spacingOverride: Int?) throws -> CGImage {
        let spacing = Double(spacingOverride ?? max(o.spacing, 0))
        let pad = Double(max(o.padding, 0))
        var rects: [CGRect] = []   // top-left coordinates
        var canvas = CGSize.zero
        switch o.layout {
        case .vertical:
            var y = pad
            let width = Double(images.map(\.width).max() ?? 0)
            for img in images {
                rects.append(CGRect(x: pad + (width - Double(img.width)) / 2, y: y, width: Double(img.width), height: Double(img.height)))
                y += Double(img.height) + spacing
            }
            canvas = CGSize(width: width + pad * 2, height: y - spacing + pad)
        case .horizontal:
            var x = pad
            let height = Double(images.map(\.height).max() ?? 0)
            for img in images {
                rects.append(CGRect(x: x, y: pad + (height - Double(img.height)) / 2, width: Double(img.width), height: Double(img.height)))
                x += Double(img.width) + spacing
            }
            canvas = CGSize(width: x - spacing + pad, height: height + pad * 2)
        case .grid:
            let cols = max(1, min(o.columns, images.count))
            let rows = Int((Double(images.count) / Double(cols)).rounded(.up))
            let widths = images.map { Double($0.width) }.sorted()
            let cellW = min(widths[widths.count / 2], 2000)
            let aspects = images.map { Double($0.height) / Double(max($0.width, 1)) }.sorted()
            let cellH = (cellW * aspects[aspects.count / 2]).rounded()
            for (i, img) in images.enumerated() {
                let cell = CGRect(x: pad + Double(i % cols) * (cellW + spacing), y: pad + Double(i / cols) * (cellH + spacing),
                                  width: cellW, height: cellH)
                let s = o.fillCells ? max(cellW / Double(img.width), cellH / Double(img.height))
                                    : min(cellW / Double(img.width), cellH / Double(img.height))
                let size = CGSize(width: Double(img.width) * s, height: Double(img.height) * s)
                rects.append(CGRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height)
                    .intersection(o.fillCells ? cell : .infinite))
                if o.fillCells { rects[i] = cell }
            }
            canvas = CGSize(width: pad * 2 + Double(cols) * cellW + Double(cols - 1) * spacing,
                            height: pad * 2 + Double(rows) * cellH + Double(rows - 1) * spacing)
        }
        let W = Int(canvas.width.rounded()), H = Int(canvas.height.rounded())
        let bg = ImageOps.cgColor(hex: o.background)
        let transparent = o.background.uppercased() == "CLEAR"
        return try ImageOps.draw(width: W, height: H, background: transparent ? nil : bg) { ctx in
            for (img, r) in zip(images, rects) {
                // Flip to Core Graphics' bottom-left origin.
                let rect = CGRect(x: r.minX, y: Double(H) - r.maxY, width: r.width, height: r.height)
                ctx.saveGState()
                if o.cornerRadius > 0 {
                    let radius = min(Double(o.cornerRadius), min(rect.width, rect.height) / 2)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    ctx.clip()
                } else {
                    ctx.clip(to: rect)
                }
                if o.layout == .grid && o.fillCells {
                    let s = max(rect.width / Double(img.width), rect.height / Double(img.height))
                    let size = CGSize(width: Double(img.width) * s, height: Double(img.height) * s)
                    ctx.draw(img, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
                } else {
                    ctx.draw(img, in: rect)
                }
                ctx.restoreGState()
            }
        }
    }
}

/// Finds where two vertically scrolled screenshots overlap.
public enum OverlapFinder {
    public struct Seam: Equatable, Sendable {
        /// Rows of the top image to keep (0..<cutTop).
        public let cutTop: Int
        /// First row of the bottom image to keep.
        public let startBottom: Int
        func overlap(topHeight: Int) -> Int { topHeight - cutTop + startBottom }
    }

    static let columns = 48

    /// Each row reduced to `columns` grey values.
    public static func signatures(_ image: CGImage) -> [[UInt8]] {
        let h = image.height
        var buf = [UInt8](repeating: 0, count: columns * h)
        buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: columns, height: h, bitsPerComponent: 8, bytesPerRow: columns,
                                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: h))
        }
        // The bitmap's first row is the image's top row.
        return (0..<h).map { Array(buf[($0 * columns)..<(($0 + 1) * columns)]) }
    }

    static func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var s = 0
        for i in 0..<min(a.count, b.count) { s += abs(Int(a[i]) - Int(b[i])) }
        return Double(s) / Double(max(a.count, 1))
    }

    static func variance(_ rows: ArraySlice<[UInt8]>) -> Double {
        let values = rows.flatMap { $0 }.map(Double.init)
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    }

    public static func find(top: [[UInt8]], bottom: [[UInt8]]) -> Seam? {
        let ha = top.count, hb = bottom.count
        guard ha > 40, hb > 40 else { return nil }
        // Fixed bars: identical rows at the same place from the top and from the bottom.
        var header = 0
        while header < min(ha, hb) / 3, diff(top[header], bottom[header]) < 1.5 { header += 1 }
        var footer = 0
        while footer < min(ha, hb) / 3, diff(top[ha - 1 - footer], bottom[hb - 1 - footer]) < 1.5 { footer += 1 }
        let window = max(12, min(80, (hb - header - footer) / 4))
        // Window in the bottom image: the first one under its header with enough row-to-row change. A window
        // without vertical detail (flat areas, plain columns) would match at many heights.
        func motion(_ start: Int) -> Double {
            var m = 0.0
            for k in start..<(start + window - 1) { m += diff(bottom[k], bottom[k + 1]) }
            return m / Double(window - 1)
        }
        var b0 = -1
        var bestMotion = (start: header + 2, value: -1.0)
        var start = header + 2
        while start + window <= hb - footer {
            let m = motion(start)
            if m >= 1.5 && variance(bottom[start..<(start + window)]) >= 40 { b0 = start; break }
            if m > bestMotion.value { bestMotion = (start, m) }
            start += 4
        }
        if b0 < 0 { b0 = bestMotion.start }
        guard b0 + window <= hb - footer else { return nil }
        var best: (row: Int, score: Double)?
        let lastStart = ha - footer - window
        guard lastStart > b0 else { return nil }
        for a0 in stride(from: lastStart, to: max(header, b0), by: -1) {
            var s = 0.0
            let limit = (best?.score ?? 6) * Double(window)
            for k in 0..<window {
                s += diff(top[a0 + k], bottom[b0 + k])
                if s > limit { break }
            }
            let score = s / Double(window)
            if best == nil || score < best!.score { best = (a0, score) }
            if score < 0.02 { break }
        }
        guard let best, best.score < 2.5 else { return nil }
        return Seam(cutTop: best.row, startBottom: b0)
    }
}
