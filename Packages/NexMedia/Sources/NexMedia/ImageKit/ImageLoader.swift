import Foundation
import CoreGraphics
import ImageIO
import NexCore

/// One picture to process: a file, or one page of a PDF.
public struct ImageItem: Sendable, Hashable {
    public let url: URL
    /// PDF page (1-based); nil for image files.
    public let page: Int?

    public var displayName: String {
        let base = url.deletingPathExtension().lastPathComponent
        return page.map { "\(base)-p\($0)" } ?? base
    }

    /// Expands picked files: PDFs become one item per page (max 500), other files one item each.
    public static func expand(_ urls: [URL]) -> [ImageItem] {
        urls.flatMap { url -> [ImageItem] in
            guard url.pathExtension.lowercased() == "pdf" else { return [ImageItem(url: url, page: nil)] }
            let pages = SecurityScoped.access(url) { CGPDFDocument(url as CFURL)?.numberOfPages ?? 0 }
            return pages > 0 ? (1...min(pages, 500)).map { ImageItem(url: url, page: $0) } : []
        }
    }

    /// Full-quality upright image, downsampled while decoding when `maxPixel` is smaller.
    public func load(maxPixel: Int? = nil) throws -> CGImage {
        if let page { return try ImageItem.renderPDF(url, page: page, maxPixel: maxPixel ?? 4096) }
        return try ImageIOKit.image(url: url, maxPixel: maxPixel)
    }

    /// Upright pixel size without decoding.
    public func size() -> CGSize {
        if let page {
            return SecurityScoped.access(url) {
                guard let p = CGPDFDocument(url as CFURL)?.page(at: page) else { return .zero }
                let box = p.getBoxRect(.cropBox)
                let rotated = p.rotationAngle % 180 != 0
                let s = 2.0 // pages are rendered at 144 dpi by default
                return rotated ? CGSize(width: box.height * s, height: box.width * s) : CGSize(width: box.width * s, height: box.height * s)
            }
        }
        return SecurityScoped.access(url) { ImageIOKit.orientedSize(url: url) }
    }

    /// Metadata of the source file (empty for PDF pages).
    public func properties() -> [String: Any] {
        page == nil ? SecurityScoped.access(url) { ImageIOKit.properties(url: url) } : [:]
    }

    /// Renders a PDF page on white so the longest side is at most `maxPixel`.
    static func renderPDF(_ url: URL, page number: Int, maxPixel: Int) throws -> CGImage {
        try SecurityScoped.access(url) {
            guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: number) else {
                throw JobFailure("Page \(number) of \(url.lastPathComponent) can't be read.")
            }
            let box = page.getBoxRect(.cropBox)
            let rotated = page.rotationAngle % 180 != 0
            let pageSize = rotated ? CGSize(width: box.height, height: box.width) : box.size
            let scale = min(2.0, Double(maxPixel) / max(pageSize.width, pageSize.height))
            let w = Int((pageSize.width * scale).rounded()), h = Int((pageSize.height * scale).rounded())
            return try ImageOps.draw(width: w, height: h, background: CGColor(gray: 1, alpha: 1)) { ctx in
                ctx.scaleBy(x: scale, y: scale)
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pageSize),
                                                         rotate: 0, preserveAspectRatio: true))
                ctx.drawPDFPage(page)
            }
        }
    }
}
