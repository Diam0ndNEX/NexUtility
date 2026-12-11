import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// Makes PDFs smaller. Text and vector art always stay as they are; images are re-encoded, and scanned
/// pages are re-rendered at a lower resolution with their searchable text rebuilt by OCR.
public struct CompressOperation: ToolOperation {
    public enum Level: String, Codable, Sendable, CaseIterable, Identifiable {
        case light, balanced, strong, custom
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var detail: String {
            switch self {
            case .light: "Re-encodes images as JPEG. Hardly visible."
            case .balanced: "Also scales images down to screen resolution."
            case .strong: "Also re-renders scanned pages at 150 DPI."
            case .custom: "Choose resolution, quality and grayscale."
            }
        }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var level: Level = .balanced
        public var dpi = 150.0
        public var quality = 0.6
        public var grayscale = false
        public var removeMetadata = false
        /// 0 = off. Otherwise tries stronger settings until the file is under this size.
        public var targetMB = 0.0
        public var skipIfBigger = true
        public var output = OutputOptions(nameTemplate: "{name} compressed")
        public init() {}
    }

    /// One concrete attempt.
    struct Plan: Equatable {
        var jpeg: Bool
        var optimize: Bool
        /// nil = leave scanned pages alone.
        var scanDPI: Double?
        var quality: Double
        var grayscale: Bool
    }

    public let sources: [PDFSource]
    public var toolID: String { CompressTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    static func plans(for o: Options) -> [Plan] {
        let base: Plan
        switch o.level {
        case .light: base = Plan(jpeg: true, optimize: false, scanDPI: nil, quality: 0.8, grayscale: false)
        case .balanced: base = Plan(jpeg: true, optimize: true, scanDPI: nil, quality: 0.7, grayscale: false)
        case .strong: base = Plan(jpeg: true, optimize: true, scanDPI: 150, quality: 0.6, grayscale: o.grayscale)
        case .custom: base = Plan(jpeg: true, optimize: o.dpi <= 150, scanDPI: o.dpi, quality: o.quality, grayscale: o.grayscale)
        }
        guard o.targetMB > 0 else { return [base] }
        // Target size: start from the chosen level and get stronger step by step.
        var steps = [base]
        let ladder: [(Double, Double)] = [(150, 0.6), (120, 0.5), (96, 0.45), (72, 0.4), (60, 0.3)]
        for (dpi, q) in ladder where (base.scanDPI ?? 1000) > dpi {
            steps.append(Plan(jpeg: true, optimize: true, scanDPI: dpi, quality: q, grayscale: o.grayscale))
        }
        if !o.grayscale, let last = steps.last { steps.append(Plan(jpeg: true, optimize: true, scanDPI: last.scanDPI, quality: last.quality, grayscale: true)) }
        return steps
    }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add a PDF to compress.") }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }
        var files: [DocsResultFile] = []
        var details: [String] = []
        var saved: Int64 = 0
        let plans = Self.plans(for: options)
        let target = Int64(options.targetMB * 1_000_000)

        for (fi, source) in sources.enumerated() {
            try context.checkCancellation()
            let doc = try PDFLoader.open(source)
            let before = DocsOutput.size(source.url)
            let analysis = (0..<doc.pageCount).map { i in doc.page(at: i).map { PageAnalyzer.analyze($0) } ?? PageContent() }
            var ocrCache: [Int: [OCRLine]] = [:]
            var best: (url: URL, bytes: Int64, plan: Plan, rebuilt: Int)?

            for (pi, plan) in plans.enumerated() {
                try context.checkCancellation()
                let fileShare = 1 / Double(sources.count)
                let report: (Double, String) -> Void = { f, m in
                    context.report((Double(fi) + (Double(pi) + f) / Double(plans.count)) * fileShare, m)
                }
                let (out, rebuilt) = try await apply(plan, to: doc, analysis: analysis, ocrCache: &ocrCache,
                                                     context: context, report: report)
                if options.removeMetadata { PDFMetadata.strip(out) }
                let url = try PDFWriter.write(out, name: "attempt-\(pi).pdf", in: context.workspace,
                                              options: PDFSaveOptions(imagesAsJPEG: plan.jpeg, optimizeImagesForScreen: plan.optimize))
                let bytes = DocsOutput.size(url)
                if best == nil || bytes < best!.bytes { best = (url, bytes, plan, rebuilt) }
                if target == 0 || bytes <= target { break }
            }
            guard let best else { continue }
            let name = NameTemplate.render(options.output.nameTemplate, name: source.baseName, index: fi + 1,
                                           count: sources.count, ext: "pdf")
            if options.skipIfBigger, before > 0, best.bytes >= before {
                details.append("\(source.url.lastPathComponent): already as small as it gets, left unchanged")
                continue
            }
            let original = options.output.destination == .replaceOriginal ? source.url : nil
            let url = try DocsOutput.deliver(best.url, name: name, original: original, options: options.output, context: context)
            saved += max(before - best.bytes, 0)
            var notes: [String] = []
            if before > 0 { notes.append("\(ByteFormat.string(before)) → \(ByteFormat.string(best.bytes))") }
            if best.rebuilt > 0 { notes.append("\(best.rebuilt.counted("scanned page")) re-rendered, text kept with OCR") }
            if target > 0, best.bytes > target { notes.append("Closest to the target: \(ByteFormat.string(best.bytes))") }
            if !analysis.contains(where: { $0.images > 0 }) {
                notes.append("Mostly text and vector art, which can't shrink much without losing quality")
            }
            files.append(DocsResultFile(url: url, pages: doc.pageCount, bytes: best.bytes, note: notes.joined(separator: " · ")))
        }
        let summary = files.isEmpty
            ? "Nothing got smaller"
            : "Compressed \(files.count.counted("file")), saved \(ByteFormat.string(saved))"
        return DocsResult(files: files, summary: summary, details: details)
    }

    /// Applies one plan: copies the document and re-renders scanned pages when the plan says so.
    private func apply(_ plan: Plan, to doc: PDFDocument, analysis: [PageContent], ocrCache: inout [Int: [OCRLine]],
                       context: JobContext, report: (Double, String) -> Void) async throws -> (PDFDocument, Int) {
        let out = DocsBatch.rebuilt(doc)
        guard let dpi = plan.scanDPI else { return (out, 0) }
        var rebuilt = 0
        for i in 0..<out.pageCount {
            try context.checkCancellation()
            report(Double(i) / Double(max(out.pageCount, 1)), "Page \(i + 1) of \(out.pageCount)")
            guard analysis.indices.contains(i), analysis[i].isScan, let page = out.page(at: i) else { continue }
            // Don't re-render a page that is already below the target resolution.
            let size = PageGeometry.displaySize(of: page)
            let currentDPI = Double(analysis[i].largestImagePixels).squareRoot() / max(Double(size.width * size.height).squareRoot() / 72, 0.01)
            if currentDPI > 0, currentDPI <= dpi * 1.1, !plan.grayscale { continue }
            guard let image = PageRenderer.image(of: page, dpi: dpi, grayscale: plan.grayscale),
                  let jpeg = ImageEncoder.jpegBacked(image, quality: plan.quality) else { continue }
            var lines: [OCRLine] = []
            if analysis[i].hasText {
                if let cached = ocrCache[i] {
                    lines = cached
                } else if let hi = PageRenderer.image(of: page, dpi: 200) {
                    var s = OCRSettings()
                    s.accuracy = .accurate
                    lines = (try? await OCREngine.recognize(hi, settings: s).lines) ?? []
                    ocrCache[i] = lines
                }
            }
            guard let newPage = PageFactory.onePage(size: size, { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(jpeg, in: CGRect(origin: .zero, size: size))
                TextLayer.draw(lines, pageSize: size, in: ctx)
            }) else { continue }
            out.removePage(at: i)
            out.insert(newPage, at: i)
            rebuilt += 1
        }
        return (out, rebuilt)
    }
}
