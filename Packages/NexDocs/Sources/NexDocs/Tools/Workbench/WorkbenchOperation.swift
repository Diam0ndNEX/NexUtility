import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// One page on the workbench: a page of a PDF, an image, or a blank page, turned by `rotation`.
public struct WorkbenchPage: Identifiable, Hashable, Sendable, Codable {
    public enum Content: Hashable, Sendable, Codable {
        case pdf(file: Int, page: Int)
        case image(URL)
        case blank(width: Double, height: Double)
    }
    public var id = UUID()
    public var content: Content
    /// Extra clockwise turn in degrees (0, 90, 180, 270).
    public var rotation = 0
    public init(_ content: Content, rotation: Int = 0) { self.content = content; self.rotation = rotation }
}

/// Saves the workbench: the pages in their order, as one PDF or as images.
public struct WorkbenchOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var asImages = false
        public var imageFormat: DocImageFormat = .png
        public var dpi = 200.0
        public var bookmarkPerFile = false
        public var output = OutputOptions(nameTemplate: "{name} edited")
        public init() {}
    }

    public let files: [PDFSource]
    public let pages: [WorkbenchPage]
    public var toolID: String { WorkbenchTool.id }
    public init(files: [PDFSource], pages: [WorkbenchPage]) { self.files = files; self.pages = pages }

    /// Builds the document (also used by the tests).
    func assemble(context: JobContext?, bookmarkPerFile: Bool = false) throws -> PDFDocument {
        let docs = try files.map { try PDFLoader.open($0) }
        let a = PDFAssembler()
        var firstOfFile: [Int: Int] = [:]
        for (i, item) in pages.enumerated() {
            try context?.checkCancellation()
            context?.report(Double(i) / Double(max(pages.count, 1)) * 0.8, "Page \(i + 1) of \(pages.count)")
            switch item.content {
            case .pdf(let file, let index):
                guard docs.indices.contains(file), let page = docs[file].page(at: index) else { continue }
                let n = a.append(page, extraRotation: item.rotation)
                if firstOfFile[file] == nil { firstOfFile[file] = n }
            case .image(let url):
                guard let image = SecurityScoped.access(url, { ImageLoader.load(url, maxPixel: 4000) }),
                      let page = PageFactory.page(image: image) else { throw DocsError.unreadableImage(url.lastPathComponent) }
                a.append(page, extraRotation: item.rotation)
            case .blank(let w, let h):
                guard let page = PageFactory.blank(size: CGSize(width: w, height: h)) else { continue }
                a.append(page, extraRotation: item.rotation)
            }
        }
        if let first = docs.first { a.copyAttributes(of: first) }
        if bookmarkPerFile {
            for (file, index) in firstOfFile.sorted(by: { $0.value < $1.value }) {
                a.addBookmark(files[file].baseName, page: index)
            }
        }
        return a.finish()
    }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !pages.isEmpty else { throw DocsError.nothingToDo("Add pages first.") }
        let access = ScopedAccess(files.map(\.url))
        defer { access.stop() }
        let doc = try assemble(context: context, bookmarkPerFile: options.bookmarkPerFile)
        let baseName = files.first?.baseName ?? "Pages"
        if options.asImages {
            var out: [DocsResultFile] = []
            let template = options.output.nameTemplate == Options().output.nameTemplate ? "{name} page {n}" : options.output.nameTemplate
            for i in 0..<doc.pageCount {
                try context.checkCancellation()
                context.report(0.8 + 0.2 * Double(i) / Double(doc.pageCount), "Image \(i + 1)")
                guard let page = doc.page(at: i) else { continue }
                let name = NameTemplate.render(template, name: baseName, index: i + 1, count: doc.pageCount,
                                               start: i + 1, end: i + 1, ext: options.imageFormat.fileExtension)
                let data: Data? = autoreleasepool {
                    PageRenderer.image(of: page, dpi: options.dpi).flatMap { ImageEncoder.data($0, format: options.imageFormat, dpi: options.dpi) }
                }
                guard let data else { throw DocsError.writeFailed(name) }
                let temp = context.workspace.appendingPathComponent(UUID().uuidString)
                try data.write(to: temp)
                out.append(DocsResultFile(url: try DocsOutput.deliver(temp, name: name, original: nil, options: options.output, context: context)))
            }
            return DocsResult(files: out, summary: "Saved \(out.count.counted("image"))")
        }
        let name = NameTemplate.render(options.output.nameTemplate, name: baseName, count: doc.pageCount, ext: "pdf")
        let temp = try PDFWriter.write(doc, name: name, in: context.workspace)
        let original = options.output.destination == .replaceOriginal && files.count == 1 ? files[0].url : nil
        let saved = try DocsOutput.deliver(temp, name: name, original: original, options: options.output, context: context)
        return DocsResult(files: [DocsResultFile(url: saved, pages: doc.pageCount)],
                          summary: "Saved \(doc.pageCount.counted("page"))")
    }
}
