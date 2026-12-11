import Foundation
import PDFKit
import NexCore

/// Order of the inputs before merging.
public enum FileSortOrder: String, Codable, Sendable, CaseIterable, Identifiable {
    case asAdded, name, dateModified
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .asAdded: "As Added"
        case .name: "Name"
        case .dateModified: "Date Modified"
        }
    }

    public func sorted(_ sources: [PDFSource]) -> [PDFSource] {
        switch self {
        case .asAdded: return sources
        case .name:
            return sources.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        case .dateModified:
            func date(_ u: URL) -> Date {
                SecurityScoped.access(u) { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            }
            return sources.sorted { date($0.url) < date($1.url) }
        }
    }
}

/// Merge PDFs (and images) into one PDF, with a bookmark per file, or interleave front and back scans.
public struct MergeOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var order: FileSortOrder = .asAdded
        public var bookmarkPerFile = true
        public var keepBookmarks = true
        /// Two PDFs: fronts from the first, backs from the second (single-sided scanner).
        public var interleave = false
        /// Backs were scanned last page first (the usual case when you flip the stack).
        public var reverseBacks = true
        public var output = OutputOptions(nameTemplate: "{name} merged")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { MergeTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add the files to merge.") }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }
        let ordered = options.order.sorted(sources)
        let assembler = PDFAssembler()

        if options.interleave {
            guard ordered.count == 2 else { throw DocsError.nothingToDo("Interleave needs exactly two PDFs: fronts, then backs.") }
            let fronts = try PDFLoader.open(ordered[0]), backs = try PDFLoader.open(ordered[1])
            let backOrder = options.reverseBacks ? Array((0..<backs.pageCount).reversed()) : Array(0..<backs.pageCount)
            let n = max(fronts.pageCount, backs.pageCount)
            for i in 0..<n {
                try context.checkCancellation()
                if let p = fronts.page(at: i) { assembler.append(p) }
                if i < backOrder.count, let p = backs.page(at: backOrder[i]) { assembler.append(p) }
                context.report(Double(i + 1) / Double(n), "Page \(i + 1) of \(n)")
            }
            assembler.copyAttributes(of: fronts)
        } else {
            for (i, source) in ordered.enumerated() {
                try context.checkCancellation()
                context.report(Double(i) / Double(ordered.count), source.url.lastPathComponent)
                let start = assembler.pageCount
                if ImageLoader.isImage(source.url) {
                    guard let image = ImageLoader.load(source.url, maxPixel: 4000),
                          let page = PageFactory.page(image: image) else { throw DocsError.unreadableImage(source.url.lastPathComponent) }
                    assembler.append(page)
                    if options.bookmarkPerFile { assembler.addBookmark(source.baseName, page: start) }
                    continue
                }
                let doc = try PDFLoader.open(source)
                if i == 0 { assembler.copyAttributes(of: doc) }
                let map = assembler.append(doc)
                let parent = options.bookmarkPerFile ? assembler.addBookmark(source.baseName, page: start) : nil
                if options.keepBookmarks { assembler.copyOutline(of: doc, pageMap: map, under: parent) }
            }
        }
        context.report(0.95, "Saving")
        let out = assembler.finish()
        let name = NameTemplate.render(options.output.nameTemplate, name: ordered[0].baseName, count: ordered.count, ext: "pdf")
        let temp = try PDFWriter.write(out, name: name, in: context.workspace)
        let saved = try DocsOutput.deliver(temp, name: name, original: nil, options: options.output, context: context)
        let file = DocsResultFile(url: saved, pages: out.pageCount)
        return DocsResult(files: [file],
                          summary: "Merged \(ordered.count.counted("file")) into \(out.pageCount.counted("page"))")
    }
}
