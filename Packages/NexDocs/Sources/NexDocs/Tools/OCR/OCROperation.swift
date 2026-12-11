import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// Makes scans searchable: recognizes text with Vision and lays it invisibly over each page.
/// Also exports plain text, Markdown and tables (CSV).
public struct OCROperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var settings = OCRSettings()
        public var searchablePDF = true
        public var plainText = false
        public var markdown = false
        public var tablesCSV = false
        /// Pages that already have text are copied unchanged.
        public var skipPagesWithText = true
        public var output = OutputOptions(nameTemplate: "{name} searchable")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { OCRTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add scanned PDFs or photos.") }
        guard options.searchablePDF || options.plainText || options.markdown || options.tablesCSV else {
            throw DocsError.nothingToDo("Choose at least one output.")
        }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }

        // Photos are combined into one document; each PDF is its own document.
        let images = sources.filter { ImageLoader.isImage($0.url) }
        let pdfs = sources.filter { !ImageLoader.isImage($0.url) }
        var jobs: [(name: String, original: URL?, pages: [PageInput])] = []
        if !images.isEmpty {
            jobs.append((images[0].baseName, nil, images.map { PageInput.image($0.url) }))
        }
        for source in pdfs {
            let doc = try PDFLoader.open(source)
            jobs.append((source.baseName, source.url, (0..<doc.pageCount).compactMap { doc.page(at: $0).map(PageInput.page) }))
        }
        let totalPages = max(jobs.reduce(0) { $0 + $1.pages.count }, 1)
        var done = 0
        var files: [DocsResultFile] = []
        var allText: [String] = []
        var details: [String] = []
        var skipped = 0, recognized = 0
        var lowConfidence: [Int] = []

        for (ji, job) in jobs.enumerated() {
            let pdfURL = context.workspace.appendingPathComponent("ocr-\(ji).pdf")
            let canvas = try (options.searchablePDF ? PDFCanvas(url: pdfURL, title: job.name) : nil)
            let assembler = PDFAssembler()
            var keepAsIs: [Int: PDFPage] = [:]
            var texts: [String] = []
            var markdown: [String] = []
            var tables: [[[String]]] = []

            for (pi, input) in job.pages.enumerated() {
                try context.checkCancellation()
                done += 1
                context.report(Double(done - 1) / Double(totalPages), "\(job.name): page \(pi + 1) of \(job.pages.count)")
                switch input {
                case .page(let page):
                    let content = PageAnalyzer.analyze(page)
                    if options.skipPagesWithText, content.hasText {
                        skipped += 1
                        texts.append(page.string ?? "")
                        markdown.append(page.string ?? "")
                        keepAsIs[pi] = page
                        canvas?.page(size: PageGeometry.displaySize(of: page)) { _ in } // placeholder, replaced below
                        continue
                    }
                    let dpi = options.settings.accuracy == .accurate ? 300.0 : 200.0
                    guard let image = autoreleasepool(invoking: { PageRenderer.image(of: page, dpi: dpi) }) else {
                        keepAsIs[pi] = page
                        canvas?.page(size: PageGeometry.displaySize(of: page)) { _ in }
                        continue
                    }
                    let result = try await OCREngine.recognize(image, settings: options.settings)
                    recognized += 1
                    if !result.lines.isEmpty, result.confidence < 0.5 { lowConfidence.append(done) }
                    texts.append(result.text)
                    let size = PageGeometry.displaySize(of: page)
                    canvas?.page(size: size) { ctx in
                        PageGeometry.draw(page, into: CGRect(origin: .zero, size: size), in: ctx)
                        TextLayer.draw(result.lines, pageSize: size, in: ctx)
                    }
                    if options.markdown || options.tablesCSV {
                        let s = try await OCREngine.structure(image)
                        markdown.append(s.markdown)
                        tables += s.tables
                    }
                case .image(let url):
                    guard let image = ImageLoader.load(url, maxPixel: 5000) else {
                        throw DocsError.unreadableImage(url.lastPathComponent)
                    }
                    let result = try await OCREngine.recognize(image, settings: options.settings)
                    recognized += 1
                    if !result.lines.isEmpty, result.confidence < 0.5 { lowConfidence.append(done) }
                    texts.append(result.text)
                    let w = CGFloat(image.width), h = CGFloat(image.height)
                    let scale = 842 / max(w, h)
                    let size = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
                    let drawn = ImageEncoder.jpegBacked(image, quality: 0.85) ?? image
                    canvas?.page(size: size) { ctx in
                        ctx.interpolationQuality = .high
                        ctx.draw(drawn, in: CGRect(origin: .zero, size: size))
                        TextLayer.draw(result.lines, pageSize: size, in: ctx)
                    }
                    if options.markdown || options.tablesCSV {
                        let s = try await OCREngine.structure(image)
                        markdown.append(s.markdown)
                        tables += s.tables
                    }
                }
            }
            canvas?.close()

            let original = options.output.destination == .replaceOriginal ? job.original : nil
            if options.searchablePDF, let made = PDFDocument(url: pdfURL) {
                // Pages that already had text go back in untouched (links, forms and quality kept).
                for i in 0..<made.pageCount {
                    if let page = keepAsIs[i] { assembler.append(page) } else if let p = made.page(at: i) { assembler.append(p) }
                }
                let out = assembler.finish()
                let name = NameTemplate.render(options.output.nameTemplate, name: job.name, index: ji + 1, count: jobs.count, ext: "pdf")
                let temp = try PDFWriter.write(out, name: name, in: context.workspace)
                let saved = try DocsOutput.deliver(temp, name: name, original: original, options: options.output, context: context)
                files.append(DocsResultFile(url: saved, pages: out.pageCount))
            }
            let joined = texts.joined(separator: "\n\n")
            allText.append(joined)
            var plain = OutputOptions(nameTemplate: "{name}")
            plain.destination = .outputFolder
            if options.plainText {
                files.append(try writeText(joined, name: job.name, ext: "txt", context: context, output: plain))
            }
            if options.markdown {
                files.append(try writeText(markdown.joined(separator: "\n\n---\n\n"), name: job.name, ext: "md", context: context, output: plain))
            }
            if options.tablesCSV {
                for (ti, table) in tables.enumerated() {
                    let n = tables.count == 1 ? "\(job.name) table" : "\(job.name) table \(ti + 1)"
                    files.append(try writeText(OCREngine.csv(table), name: n, ext: "csv", context: context, output: plain))
                }
                if tables.isEmpty { details.append("\(job.name): no tables found") }
            }
        }
        if skipped > 0 { details.append("\(skipped.counted("page")) already had text and were kept as they are") }
        if !lowConfidence.isEmpty {
            details.append("Low confidence on page \(lowConfidence.map(String.init).joined(separator: ", ")) (handwriting or a blurry scan?)")
        }
        let text = allText.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        return DocsResult(files: files, summary: "Recognized \(words.counted("word")) on \(recognized.counted("page"))",
                          details: details, text: text)
    }

    enum PageInput {
        case page(PDFPage)
        case image(URL)
    }

    private func writeText(_ text: String, name: String, ext: String, context: JobContext,
                           output: OutputOptions) throws -> DocsResultFile {
        let fileName = NameTemplate.sanitize(name) + "." + ext
        let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + ext)
        try Data(text.utf8).write(to: temp)
        return DocsResultFile(url: try DocsOutput.deliver(temp, name: fileName, original: nil, options: output, context: context))
    }
}
