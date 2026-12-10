import Foundation
import PDFKit
import CoreGraphics
import CoreText
import NexCore

/// Adds page numbers and a text watermark. Pages are redrawn upright with Core Graphics; text stays selectable.
public struct StampOperation: ToolOperation {
    public enum Position: String, Codable, Sendable, CaseIterable, Identifiable {
        case bottomCenter, bottomRight, bottomLeft, topCenter, topRight, topLeft
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .bottomCenter: "Bottom Center"
            case .bottomRight: "Bottom Right"
            case .bottomLeft: "Bottom Left"
            case .topCenter: "Top Center"
            case .topRight: "Top Right"
            case .topLeft: "Top Left"
            }
        }
    }
    public enum NumberFormat: String, Codable, Sendable, CaseIterable, Identifiable {
        case plain, page, pageOf, slash, dashes
        public var id: String { rawValue }
        public func text(_ n: Int, of total: Int) -> String {
            switch self {
            case .plain: "\(n)"
            case .page: "Page \(n)"
            case .pageOf: "Page \(n) of \(total)"
            case .slash: "\(n) / \(total)"
            case .dashes: "– \(n) –"
            }
        }
        public var title: String { text(1, of: 10) }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var numbers = true
        public var position: Position = .bottomCenter
        public var format: NumberFormat = .pageOf
        public var startAt = 1
        public var skipFirst = false
        public var numberSize = 10.0
        public var marginMM = 10.0
        public var watermark = false
        public var watermarkText = "CONFIDENTIAL"
        public var watermarkSize = 60.0
        public var watermarkOpacity = 0.15
        public var watermarkAngle = 45.0
        public var watermarkTile = false
        public var watermarkHex = "#FF3B30"
        public var pages = "all"
        public var output = OutputOptions(nameTemplate: "{name} stamped")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { StampTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard options.numbers || (options.watermark && !options.watermarkText.isEmpty) else {
            throw DocsError.nothingToDo("Turn on page numbers or a watermark.")
        }
        let files = try DocsBatch.each(sources, output: options.output, context: context) { doc, source in
            let chosen = Set(try PageRanges.pages(options.pages, pageCount: doc.pageCount))
            let temp = context.workspace.appendingPathComponent(UUID().uuidString + ".pdf")
            let canvas = try PDFCanvas(url: temp, title: PDFMetadata(doc).title)
            let total = doc.pageCount
            // Numbering counts the pages that get a number (skip first = the cover isn't counted).
            let numbered = (0..<total).filter { chosen.contains($0) && !(options.skipFirst && $0 == 0) }
            let numberOf = Dictionary(uniqueKeysWithValues: numbered.enumerated().map { ($1, $0 + options.startAt) })
            let lastNumber = (numbered.count - 1) + options.startAt
            for i in 0..<total {
                try context.checkCancellation()
                context.report(Double(i) / Double(total), "Page \(i + 1) of \(total)")
                guard let page = doc.page(at: i) else { continue }
                let size = PageGeometry.displaySize(of: page)
                canvas.page(size: size) { ctx in
                    PageGeometry.draw(page, into: CGRect(origin: .zero, size: size), in: ctx)
                    guard chosen.contains(i) else { return }
                    if options.watermark { Self.watermark(options, size: size, ctx: ctx) }
                    if options.numbers, let n = numberOf[i] {
                        Self.number(options.format.text(n, of: lastNumber), options: options, size: size, ctx: ctx)
                    }
                }
            }
            canvas.close()
            guard let made = PDFDocument(url: temp) else { throw DocsError.writeFailed(source.url.lastPathComponent) }
            let a = PDFAssembler()
            let map = a.append(made)
            a.copyAttributes(of: doc)
            a.copyOutline(of: doc, pageMap: map)
            return DocsBatch.Change(document: a.finish())
        }
        return DocsResult(files: files, summary: "Stamped \(files.count.counted("file"))")
    }

    static func number(_ text: String, options: Options, size: CGSize, ctx: CGContext) {
        let fontSize = CGFloat(max(options.numberSize, 4))
        let line = TextDraw.line(text, size: fontSize, color: CGColor(gray: 0.15, alpha: 1))
        let w = TextDraw.width(line)
        let m = Units.points(mm: options.marginMM)
        let x: CGFloat
        switch options.position {
        case .bottomLeft, .topLeft: x = m
        case .bottomRight, .topRight: x = size.width - m - w
        default: x = (size.width - w) / 2
        }
        let top = [Position.topLeft, Position.topCenter, Position.topRight].contains(options.position)
        let y = top ? size.height - m - fontSize * 0.8 : m
        TextDraw.draw(text, at: CGPoint(x: x, y: y), size: fontSize, color: CGColor(gray: 0.15, alpha: 1), in: ctx)
    }

    static func watermark(_ o: Options, size: CGSize, ctx: CGContext) {
        let color = ImagesToPDFOperation.color(hex: o.watermarkHex) ?? CGColor(gray: 0.5, alpha: 1)
        let fontSize = CGFloat(max(o.watermarkSize, 6))
        let line = TextDraw.line(o.watermarkText, size: fontSize, color: color, bold: true)
        let w = TextDraw.width(line)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(min(max(o.watermarkOpacity, 0.02), 1)))
        let angle = CGFloat(o.watermarkAngle) * .pi / 180
        func stamp(at center: CGPoint) {
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: angle)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: -w / 2, y: -fontSize / 3)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        if o.watermarkTile {
            let stepX = max(w * 0.9, 120), stepY = max(fontSize * 3, 80)
            var y: CGFloat = 0, row = 0
            while y < size.height + stepY {
                var x: CGFloat = row % 2 == 0 ? 0 : stepX / 2
                while x < size.width + stepX { stamp(at: CGPoint(x: x, y: y)); x += stepX }
                y += stepY; row += 1
            }
        } else {
            stamp(at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        ctx.restoreGState()
    }
}
