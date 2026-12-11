import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// Puts 2, 4, 6 or 9 pages on one sheet (handouts, saving paper).
public struct NUpOperation: ToolOperation {
    public enum Sheet: String, Codable, Sendable, CaseIterable, Identifiable {
        case a4, letter, a3, sameAsFirst
        public var id: String { rawValue }
        public var title: String { self == .sameAsFirst ? "Same as First Page" : PaperSize(rawValue: rawValue)?.title ?? rawValue }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var perSheet = 2
        public var sheet: Sheet = Sheet(rawValue: PaperSize.regionalDefault.rawValue) ?? .a4
        public var borders = true
        public var marginMM = 8.0
        public var output = OutputOptions(nameTemplate: "{name} {count}-up")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { NUpTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        let n = [2, 4, 6, 9].contains(options.perSheet) ? options.perSheet : 2
        var output = options.output
        output.nameTemplate = output.nameTemplate.replacingOccurrences(of: "{count}", with: String(n))
        let files = try DocsBatch.each(sources, output: output, context: context) { doc, source in
            guard let first = doc.page(at: 0) else { throw DocsError.noPages(source.url.lastPathComponent) }
            var sheet = options.sheet == .sameAsFirst ? PageGeometry.displaySize(of: first)
                : (PaperSize(rawValue: options.sheet.rawValue)?.size ?? PaperSize.a4.size)
            // 2 and 6 up of portrait pages sit best on a landscape sheet.
            let firstSize = PageGeometry.displaySize(of: first)
            let portraitPages = firstSize.height >= firstSize.width
            let wantLandscape = (n == 2 || n == 6) == portraitPages
            if wantLandscape != (sheet.width > sheet.height) { sheet = CGSize(width: sheet.height, height: sheet.width) }
            let (cols, rows) = ImagesToPDFOperation.grid(n, landscape: sheet.width > sheet.height)
            let margin = Units.points(mm: options.marginMM)
            let content = CGRect(origin: .zero, size: sheet).insetBy(dx: margin, dy: margin)
            let gap: CGFloat = 6
            let cellW = (content.width - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH = (content.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            let temp = context.workspace.appendingPathComponent(UUID().uuidString + ".pdf")
            let canvas = try PDFCanvas(url: temp, title: PDFMetadata(doc).title)
            var index = 0
            while index < doc.pageCount {
                try context.checkCancellation()
                context.report(Double(index) / Double(doc.pageCount), "Sheet \(index / n + 1)")
                let pages = (index..<min(index + n, doc.pageCount)).compactMap { doc.page(at: $0) }
                index += n
                canvas.page(size: sheet) { ctx in
                    for (i, page) in pages.enumerated() {
                        let col = i % cols, row = i / cols
                        let cell = CGRect(x: content.minX + CGFloat(col) * (cellW + gap),
                                          y: content.maxY - CGFloat(row + 1) * cellH - CGFloat(row) * gap,
                                          width: cellW, height: cellH)
                        PageGeometry.draw(page, into: cell, in: ctx)
                        if options.borders {
                            let s = PageGeometry.displaySize(of: page)
                            let scale = min(cell.width / s.width, cell.height / s.height)
                            let r = CGRect(x: cell.midX - s.width * scale / 2, y: cell.midY - s.height * scale / 2,
                                           width: s.width * scale, height: s.height * scale)
                            ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
                            ctx.setLineWidth(0.5)
                            ctx.stroke(r)
                        }
                    }
                }
            }
            canvas.close()
            guard let made = PDFDocument(url: temp) else { throw DocsError.writeFailed(source.url.lastPathComponent) }
            made.documentAttributes = doc.documentAttributes
            return DocsBatch.Change(document: made)
        }
        return DocsResult(files: files, summary: "Made \(files.count.counted("\(n)-up file"))")
    }
}
