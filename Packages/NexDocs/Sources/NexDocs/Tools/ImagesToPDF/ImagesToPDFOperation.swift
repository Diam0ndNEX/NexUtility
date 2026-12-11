import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// Makes a PDF from photos and images: page size, margins, fit or fill, grids, captions.
public struct ImagesToPDFOperation: ToolOperation {
    public enum PageSizeChoice: String, Codable, Sendable, CaseIterable, Identifiable {
        case a4, letter, legal, a5, a3, fitImage, custom
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .fitImage: "Fit to Image"
            case .custom: "Custom"
            default: PaperSize(rawValue: rawValue)?.title ?? rawValue
            }
        }
    }
    public enum Orientation: String, Codable, Sendable, CaseIterable, Identifiable {
        case auto, portrait, landscape
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
    }
    public enum Scaling: String, Codable, Sendable, CaseIterable, Identifiable {
        case fit, fill
        public var id: String { rawValue }
        public var title: String { self == .fit ? "Fit (whole image)" : "Fill (crop edges)" }
    }
    public enum Sort: String, Codable, Sendable, CaseIterable, Identifiable {
        case asAdded, name, dateTaken
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .asAdded: "As Added"
            case .name: "Name"
            case .dateTaken: "Date Taken"
            }
        }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var pageSize: PageSizeChoice = PageSizeChoice(rawValue: PaperSize.regionalDefault.rawValue) ?? .a4
        public var customWidthMM = 210.0
        public var customHeightMM = 297.0
        public var orientation: Orientation = .auto
        public var marginMM = 10.0
        public var scaling: Scaling = .fit
        /// Images per page: 1, 2, 4, 6 or 9.
        public var perPage = 1
        public var backgroundHex = "#FFFFFF"
        public var quality = 0.85
        public var sort: Sort = .asAdded
        public var captions = false
        public var output = OutputOptions(nameTemplate: "{name}")
        public init() {}
    }

    public let images: [URL]
    public var toolID: String { ImagesToPDFTool.id }
    public init(images: [URL]) { self.images = images }

    static func sorted(_ urls: [URL], by sort: Sort) -> [URL] {
        switch sort {
        case .asAdded: return urls
        case .name: return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        case .dateTaken:
            let dates = Dictionary(uniqueKeysWithValues: urls.map { u in
                (u, SecurityScoped.access(u) { ImageLoader.dateTaken(u) ?? ((try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) })
            })
            return urls.sorted { (dates[$0] ?? .distantPast) < (dates[$1] ?? .distantPast) }
        }
    }

    /// Grid of cells for `n` images per page.
    static func grid(_ n: Int, landscape: Bool) -> (cols: Int, rows: Int) {
        switch n {
        case 2: return landscape ? (2, 1) : (1, 2)
        case 4: return (2, 2)
        case 6: return landscape ? (3, 2) : (2, 3)
        case 9: return (3, 3)
        default: return (1, 1)
        }
    }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        let unique = Array(NSOrderedSet(array: images)) as? [URL] ?? images
        guard !unique.isEmpty else { throw DocsError.nothingToDo("Add photos or images.") }
        let access = ScopedAccess(unique)
        defer { access.stop() }
        let ordered = Self.sorted(unique, by: options.sort)
        let perPage = [1, 2, 4, 6, 9].contains(options.perPage) ? options.perPage : 1
        let name = NameTemplate.render(options.output.nameTemplate == "{name}" && ordered.count > 1 ? "{name} and more" : options.output.nameTemplate,
                                       name: ordered[0].deletingPathExtension().lastPathComponent, count: ordered.count, ext: "pdf")
        let temp = context.workspace.appendingPathComponent(UUID().uuidString + ".pdf")
        let canvas = try PDFCanvas(url: temp, title: (name as NSString).deletingPathExtension)
        let background = Self.color(hex: options.backgroundHex)
        let margin = Units.points(mm: options.marginMM)
        let captionHeight: CGFloat = options.captions ? 16 : 0
        let maxPixel = perPage == 1 ? 4000 : 2400
        var failures: [String] = []

        var index = 0
        while index < ordered.count {
            try context.checkCancellation()
            let batch = Array(ordered[index..<min(index + perPage, ordered.count)])
            var loaded: [(URL, CGImage)] = []
            for url in batch {
                if let img = autoreleasepool(invoking: { ImageLoader.load(url, maxPixel: maxPixel) }) {
                    loaded.append((url, img))
                } else {
                    failures.append(url.lastPathComponent)
                }
            }
            index += batch.count
            context.report(Double(index) / Double(ordered.count), "Image \(index) of \(ordered.count)")
            guard let first = loaded.first?.1 else { continue }
            let imageLandscape = first.width > first.height
            let pageSize = self.pageSize(options, firstImage: first, landscape: imageLandscape, perPage: perPage)
            let (cols, rows) = Self.grid(perPage, landscape: pageSize.width > pageSize.height)
            let content = CGRect(origin: .zero, size: pageSize).insetBy(dx: margin, dy: margin)
            let gap: CGFloat = perPage > 1 ? 8 : 0
            let cellW = (content.width - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH = (content.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            let quality = options.quality
            canvas.page(size: pageSize) { ctx in
                if let background {
                    ctx.setFillColor(background)
                    ctx.fill(CGRect(origin: .zero, size: pageSize))
                }
                for (i, item) in loaded.enumerated() {
                    let col = i % cols, row = i / cols
                    // Rows run top to bottom.
                    let cell = CGRect(x: content.minX + CGFloat(col) * (cellW + gap),
                                      y: content.maxY - CGFloat(row + 1) * cellH - CGFloat(row) * gap,
                                      width: cellW, height: cellH)
                    let imageArea = CGRect(x: cell.minX, y: cell.minY + captionHeight, width: cell.width,
                                           height: max(cell.height - captionHeight, 1))
                    let image = ImageEncoder.jpegBacked(item.1, quality: quality) ?? item.1
                    Self.draw(image, in: imageArea, scaling: options.scaling, ctx: ctx)
                    if options.captions {
                        let text = item.0.lastPathComponent
                        let l = TextDraw.line(text, size: 9, color: CGColor(gray: 0.3, alpha: 1))
                        let x = cell.midX - min(TextDraw.width(l), cell.width) / 2
                        TextDraw.draw(text, at: CGPoint(x: max(x, cell.minX), y: cell.minY + 4), size: 9,
                                      color: CGColor(gray: 0.3, alpha: 1), in: ctx)
                    }
                }
            }
        }
        canvas.close()
        guard canvas.pageCount > 0 else { throw DocsError.unreadableImage(failures.first ?? "The images") }
        let saved = try DocsOutput.deliver(temp, name: name, original: nil, options: options.output, context: context)
        var details: [String] = []
        if !failures.isEmpty { details.append("Skipped (not readable): \(failures.joined(separator: ", "))") }
        return DocsResult(files: [DocsResultFile(url: saved, pages: canvas.pageCount)],
                          summary: "Made a \(canvas.pageCount.counted("page")) PDF from \((ordered.count - failures.count).counted("image"))",
                          details: details)
    }

    private func pageSize(_ o: Options, firstImage: CGImage, landscape: Bool, perPage: Int) -> CGSize {
        var size: CGSize
        switch o.pageSize {
        case .fitImage:
            // Image at 150 DPI plus margins, capped to A3 so huge panoramas stay printable.
            let w = CGFloat(firstImage.width) * 72 / 150, h = CGFloat(firstImage.height) * 72 / 150
            let cap = PaperSize.a3.size.height
            let scale = min(1, cap / max(w, h))
            let m = Units.points(mm: o.marginMM) * 2
            return CGSize(width: (w * scale + m).rounded(), height: (h * scale + m).rounded())
        case .custom:
            size = CGSize(width: Units.points(mm: max(o.customWidthMM, 20)), height: Units.points(mm: max(o.customHeightMM, 20)))
        default:
            size = PaperSize(rawValue: o.pageSize.rawValue)?.size ?? PaperSize.a4.size
        }
        let wantLandscape: Bool
        switch o.orientation {
        case .portrait: wantLandscape = false
        case .landscape: wantLandscape = true
        case .auto: wantLandscape = perPage == 1 ? landscape : false
        }
        if wantLandscape != (size.width > size.height) { size = CGSize(width: size.height, height: size.width) }
        return size
    }

    static func draw(_ image: CGImage, in rect: CGRect, scaling: Scaling, ctx: CGContext) {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = scaling == .fit ? min(rect.width / w, rect.height / h) : max(rect.width / w, rect.height / h)
        let size = CGSize(width: w * scale, height: h * scale)
        let target = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: target)
        ctx.restoreGState()
    }

    /// "#RRGGBB" → colour; nil for white (nothing to paint).
    static func color(hex: String) -> CGColor? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16), v != 0xFFFFFF else { return nil }
        return CGColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
