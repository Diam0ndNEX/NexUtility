import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// Trims page margins: detects the white border automatically or cuts fixed margins.
public struct CropOperation: ToolOperation {
    public enum Mode: String, Codable, Sendable, CaseIterable, Identifiable {
        case auto, manual
        public var id: String { rawValue }
        public var title: String { self == .auto ? "Detect White Margins" : "Fixed Margins" }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var mode: Mode = .auto
        /// Auto: space kept around the content, in mm.
        public var paddingMM = 5.0
        /// Auto: one crop box for all pages (the union), so pages stay the same size.
        public var sameForAllPages = true
        public var topMM = 10.0
        public var bottomMM = 10.0
        public var leftMM = 10.0
        public var rightMM = 10.0
        public var pages = "all"
        public var output = OutputOptions(nameTemplate: "{name} cropped")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { CropTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        var cropped = 0
        let files = try DocsBatch.each(sources, output: options.output, context: context) { doc, _ in
            let out = DocsBatch.rebuilt(doc)
            let pages = try PageRanges.pages(options.pages, pageCount: out.pageCount)
            var displayRects: [Int: CGRect] = [:]
            for (i, index) in pages.enumerated() {
                try context.checkCancellation()
                context.report(Double(i) / Double(pages.count), "Page \(index + 1)")
                guard let page = out.page(at: index) else { continue }
                let size = PageGeometry.displaySize(of: page)
                let full = CGRect(origin: .zero, size: size)
                switch options.mode {
                case .manual:
                    let r = CGRect(x: Units.points(mm: options.leftMM), y: Units.points(mm: options.bottomMM),
                                   width: size.width - Units.points(mm: options.leftMM + options.rightMM),
                                   height: size.height - Units.points(mm: options.topMM + options.bottomMM))
                    guard r.width > 20, r.height > 20 else {
                        throw DocsError.nothingToDo("The margins are larger than page \(index + 1).")
                    }
                    displayRects[index] = r
                case .auto:
                    if let content = autoreleasepool(invoking: { Self.contentRect(of: page) }) {
                        let pad = Units.points(mm: options.paddingMM)
                        displayRects[index] = content.insetBy(dx: -pad, dy: -pad).intersection(full)
                    }
                }
            }
            if options.mode == .auto, options.sameForAllPages, let first = displayRects.values.first {
                let union = displayRects.values.reduce(first) { $0.union($1) }
                for index in displayRects.keys { displayRects[index] = union }
            }
            for (index, rect) in displayRects {
                guard let page = out.page(at: index) else { continue }
                let box = page.bounds(for: .cropBox)
                let toDisplay = PageGeometry.transform(box: box, rotation: page.rotation, scale: 1)
                let pageRect = rect.applying(toDisplay.inverted()).intersection(box)
                guard !pageRect.isNull, pageRect.width > 10, pageRect.height > 10 else { continue }
                if abs(pageRect.width - box.width) > 0.5 || abs(pageRect.height - box.height) > 0.5 {
                    page.setBounds(pageRect, for: .cropBox)
                    cropped += 1
                }
            }
            return DocsBatch.Change(document: out)
        }
        return DocsResult(files: files, summary: "Cropped \(cropped.counted("page")) in \(files.count.counted("file"))")
    }

    /// The area with ink, in upright page points (origin bottom-left). Nil for an empty page.
    static func contentRect(of page: PDFPage, dpi: Double = 50, threshold: UInt8 = 240) -> CGRect? {
        guard let image = PageRenderer.image(of: page, dpi: dpi, grayscale: true) else { return nil }
        let w = image.width, h = image.height
        guard let ctx = PageRenderer.bitmap(width: w, height: h, grayscale: true), let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let row = ctx.bytesPerRow
        let p = data.bindMemory(to: UInt8.self, capacity: row * h)
        var minX = w, maxX = -1, minRow = h, maxRow = -1
        for r in 0..<h {
            let base = r * row
            for x in 0..<w where p[base + x] < threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if r < minRow { minRow = r }
                if r > maxRow { maxRow = r }
            }
        }
        guard maxX >= minX, maxRow >= minRow else { return nil }
        let size = PageGeometry.displaySize(of: page)
        let sx = size.width / CGFloat(w), sy = size.height / CGFloat(h)
        // Bitmap row 0 is the top of the page.
        return CGRect(x: CGFloat(minX) * sx, y: CGFloat(h - 1 - maxRow) * sy,
                      width: CGFloat(maxX - minX + 1) * sx, height: CGFloat(maxRow - minRow + 1) * sy)
    }
}
