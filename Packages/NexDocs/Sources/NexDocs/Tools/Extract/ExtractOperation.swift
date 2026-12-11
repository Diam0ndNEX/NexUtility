import Foundation
import PDFKit
import NexCore

/// Takes chosen pages out of PDFs: as one new PDF, a PDF per page, or images.
public struct ExtractOperation: ToolOperation {
    public enum Mode: String, Codable, Sendable, CaseIterable, Identifiable {
        case onePDF, pdfPerPage, images
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .onePDF: "One PDF"
            case .pdfPerPage: "A PDF per Page"
            case .images: "Images"
            }
        }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var pages = "1-3"
        public var mode: Mode = .onePDF
        public var imageFormat: DocImageFormat = .png
        public var dpi = 200.0
        public var quality = 0.85
        public var output = OutputOptions(nameTemplate: "{name} pages")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { ExtractTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add a PDF to extract pages from.") }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }
        var files: [DocsResultFile] = []
        var total = 0
        for (fi, source) in sources.enumerated() {
            let doc = try PDFLoader.open(source)
            let pages = try PageRanges.pages(options.pages, pageCount: doc.pageCount)
            total += pages.count
            let base = Double(fi) / Double(sources.count)
            switch options.mode {
            case .onePDF:
                let a = PDFAssembler()
                let map = a.append(doc, pages: pages)
                a.copyAttributes(of: doc)
                a.copyOutline(of: doc, pageMap: map)
                let out = a.finish()
                let name = NameTemplate.render(options.output.nameTemplate, name: source.baseName,
                                               start: (pages.first ?? 0) + 1, end: (pages.last ?? 0) + 1, ext: "pdf")
                let temp = try PDFWriter.write(out, name: name, in: context.workspace)
                let saved = try DocsOutput.deliver(temp, name: name, original: nil, options: options.output, context: context)
                files.append(DocsResultFile(url: saved, pages: out.pageCount))
            case .pdfPerPage, .images:
                for (i, index) in pages.enumerated() {
                    try context.checkCancellation()
                    context.report(base + Double(i) / Double(pages.count) / Double(sources.count),
                                   "\(source.url.lastPathComponent): page \(index + 1)")
                    guard let page = doc.page(at: index) else { continue }
                    let template = options.output.nameTemplate == Options().output.nameTemplate
                        ? "{name} page {page}" : options.output.nameTemplate
                    if options.mode == .pdfPerPage {
                        let a = PDFAssembler()
                        a.append(page)
                        let name = NameTemplate.render(template, name: source.baseName, index: i + 1, count: pages.count,
                                                       start: index + 1, end: index + 1, ext: "pdf")
                        let temp = try PDFWriter.write(a.finish(), name: name, in: context.workspace)
                        files.append(DocsResultFile(url: try DocsOutput.deliver(temp, name: name, original: nil,
                                                                                options: options.output, context: context), pages: 1))
                    } else {
                        let name = NameTemplate.render(template, name: source.baseName, index: i + 1, count: pages.count,
                                                       start: index + 1, end: index + 1, ext: options.imageFormat.fileExtension)
                        let data: Data? = autoreleasepool {
                            PageRenderer.image(of: page, dpi: options.dpi).flatMap {
                                ImageEncoder.data($0, format: options.imageFormat, quality: options.quality, dpi: options.dpi)
                            }
                        }
                        guard let data else { throw DocsError.writeFailed(name) }
                        let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + options.imageFormat.fileExtension)
                        try data.write(to: temp)
                        files.append(DocsResultFile(url: try DocsOutput.deliver(temp, name: name, original: nil,
                                                                                options: options.output, context: context)))
                    }
                }
            }
        }
        let what = options.mode == .images ? "image" : "page"
        return DocsResult(files: files, summary: "Extracted \(total.counted(what)) into \(files.count.counted("file"))")
    }
}
