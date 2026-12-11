import Foundation
import PDFKit
import CoreGraphics
import CoreText
import NexCore

/// Standard paper sizes in points (1 pt = 1/72 inch).
public enum PaperSize: String, Codable, Sendable, CaseIterable, Identifiable {
    case a4, letter, legal, a5, a3
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .a4: "A4"
        case .letter: "US Letter"
        case .legal: "US Legal"
        case .a5: "A5"
        case .a3: "A3"
        }
    }
    /// Portrait size.
    public var size: CGSize {
        switch self {
        case .a4: CGSize(width: 595.28, height: 841.89)
        case .letter: CGSize(width: 612, height: 792)
        case .legal: CGSize(width: 612, height: 1008)
        case .a5: CGSize(width: 419.53, height: 595.28)
        case .a3: CGSize(width: 841.89, height: 1190.55)
        }
    }
    /// A4 in most of the world, Letter where Letter is used.
    public static var regionalDefault: PaperSize {
        let r = Locale.current.region?.identifier ?? ""
        return ["US", "CA", "MX", "PH", "CL", "CO", "VE"].contains(r) ? .letter : .a4
    }
}

public enum Units {
    public static func points(mm: Double) -> CGFloat { CGFloat(mm / 25.4 * 72) }
}

/// Pages made from scratch: images and blank pages, as PDFKit pages backed by a real PDF stream.
public enum PageFactory {
    /// One page showing `image`, sized so its long side is `longSide` points (aspect kept).
    public static func page(image: CGImage, longSide: CGFloat = 842, jpegQuality: Double? = 0.9) -> PDFPage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0 else { return nil }
        let scale = longSide / max(w, h)
        let size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        let drawn = jpegQuality.flatMap { ImageEncoder.jpegBacked(image, quality: $0) } ?? image
        return onePage(size: size) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(drawn, in: CGRect(origin: .zero, size: size))
        }
    }

    /// A blank page of `size` filled with `color` (white by default).
    public static func blank(size: CGSize, color: CGColor? = nil) -> PDFPage? {
        onePage(size: size) { ctx in
            if let color {
                ctx.setFillColor(color)
                ctx.fill(CGRect(origin: .zero, size: size))
            }
        }
    }

    /// A one-page PDF drawn by `draw`, returned as a PDFKit page.
    public static func onePage(size: CGSize, _ draw: (CGContext) -> Void) -> PDFPage? {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        PDFCanvas.beginPage(ctx, size: size)
        draw(ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0)
    }
}

/// Text drawing helpers for stamps, captions and samples.
enum TextDraw {
    static func font(_ size: CGFloat, bold: Bool = false) -> CTFont {
        CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
    }

    static func line(_ text: String, size: CGFloat, color: CGColor, bold: Bool = false) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold: bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    /// Draws `text` with its baseline-left at `point`.
    static func draw(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, bold: Bool = false, in ctx: CGContext) {
        let l = line(text, size: size, color: color, bold: bold)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = point
        CTLineDraw(l, ctx)
        ctx.restoreGState()
    }
}

/// Generated documents: UI tour demo files and test fixtures.
enum SampleDocs {
    static let paragraphs = [
        "NexUtility keeps every document tool in one place.",
        "Merge, split, compress and make scans searchable on iPhone and iPad.",
        "Everything runs on this device. Nothing is uploaded.",
    ]

    /// A text PDF: each page has a heading "Page N" and a few lines of text. Optional bookmarks per page.
    static func textPDF(pages: Int, url: URL, size: CGSize = PaperSize.a4.size, bookmarks: Bool = false,
                        title: String = "Sample") throws {
        let canvas = try PDFCanvas(url: url, title: title)
        let black = CGColor(gray: 0, alpha: 1)
        for n in 1...max(pages, 1) {
            canvas.page(size: size) { ctx in
                TextDraw.draw("Page \(n)", at: CGPoint(x: 60, y: size.height - 100), size: 32, color: black, bold: true, in: ctx)
                for (i, p) in paragraphs.enumerated() {
                    TextDraw.draw(p, at: CGPoint(x: 60, y: size.height - 160 - CGFloat(i) * 24), size: 14, color: black, in: ctx)
                }
                ctx.setFillColor(CGColor(red: 0.98, green: 0.45, blue: 0.09, alpha: 1))
                ctx.fill(CGRect(x: 60, y: 120, width: size.width - 120, height: 8))
            }
        }
        canvas.close()
        guard bookmarks, let doc = PDFDocument(url: url) else { return }
        let a = PDFAssembler()
        let map = a.append(doc)
        for i in 0..<doc.pageCount { a.addBookmark("Chapter \(i + 1)", page: map[i] ?? i) }
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".pdf")
<<<<<<< HEAD
        a.copyAttributes(of: doc)
        let out = a.finish()
        var attrs = out.documentAttributes ?? [:]
        attrs[PDFDocumentAttribute.titleAttribute] = title
        attrs[PDFDocumentAttribute.authorAttribute] = "NexUtility"
        attrs[PDFDocumentAttribute.subjectAttribute] = "Sample document"
        out.documentAttributes = attrs
        try PDFWriter.write(out, to: temp)
=======
        try PDFWriter.write(a.finish(), to: temp)
>>>>>>> origin/main
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
    }

    /// A scan-like PDF: every page is one big photo-like image and no text.
    static func scannedPDF(pages: Int, url: URL, pixels: CGSize = CGSize(width: 1654, height: 2339)) throws {
        let canvas = try PDFCanvas(url: url, title: "Scan")
        for n in 1...max(pages, 1) {
            guard let image = noisyImage(width: Int(pixels.width), height: Int(pixels.height), seed: n) else { continue }
            canvas.page(size: PaperSize.a4.size) { ctx in
                ctx.draw(image, in: CGRect(origin: .zero, size: PaperSize.a4.size))
            }
        }
        canvas.close()
    }

    /// A photo-like bitmap (gradients plus noise) that compresses like a real scan.
    static func noisyImage(width: Int, height: Int, seed: Int) -> CGImage? {
        guard let ctx = PageRenderer.bitmap(width: width, height: height, grayscale: false),
              let data = ctx.data else { return nil }
        let bytesPerRow = ctx.bytesPerRow
        let p = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        var state = UInt32(truncatingIfNeeded: 2_463_534_242 &+ seed &* 7919)
        for y in 0..<height {
            for x in 0..<width {
                state ^= state << 13; state ^= state >> 17; state ^= state << 5
                let noise = Int(state & 0x3F) - 32
                let o = y * bytesPerRow + x * 4
                p[o] = UInt8(clamping: 200 + noise - (x * 60 / max(width, 1)))
                p[o + 1] = UInt8(clamping: 190 + noise - (y * 50 / max(height, 1)))
                p[o + 2] = UInt8(clamping: 170 + noise)
                p[o + 3] = 255
            }
        }
        return ctx.makeImage()
    }

    /// A white bitmap with black text lines (OCR fixtures).
    static func textImage(_ lines: [String], width: Int = 1700, height: Int = 2200, fontSize: CGFloat = 64) -> CGImage? {
        guard let ctx = PageRenderer.bitmap(width: width, height: height, grayscale: false) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let black = CGColor(gray: 0, alpha: 1)
        for (i, text) in lines.enumerated() {
            TextDraw.draw(text, at: CGPoint(x: 120, y: CGFloat(height) - 220 - CGFloat(i) * fontSize * 1.8),
                          size: fontSize, color: black, in: ctx)
        }
        return ctx.makeImage()
    }

    /// Demo files for the UI tour (-NexDemoData YES): written once into Documents/Sample.
    static func demoFiles() -> [URL] {
        let folder = NexPaths.documents.appendingPathComponent("Sample", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let report = folder.appendingPathComponent("Quarterly Report.pdf")
        let scan = folder.appendingPathComponent("Scanned Letter.pdf")
        if !FileManager.default.fileExists(atPath: report.path) {
            try? textPDF(pages: 8, url: report, bookmarks: true, title: "Quarterly Report")
        }
        if !FileManager.default.fileExists(atPath: scan.path) {
            if let image = textImage(["Dear customer,", "Thank you for your letter.", "Kind regards"]) {
                let canvas = try? PDFCanvas(url: scan, title: "Scanned Letter")
                canvas?.page(size: PaperSize.a4.size) { $0.draw(image, in: CGRect(origin: .zero, size: PaperSize.a4.size)) }
                canvas?.close()
            }
        }
        return [report, scan].filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
