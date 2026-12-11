import Foundation
import PDFKit
import NexCore

/// Everything worth knowing about a PDF, for the Info tool.
public struct PDFReport: Sendable, Equatable {
    public var fileName: String
    public var bytes: Int64
    public var pages: Int
    public var version: String
    public var encrypted: Bool
    public var locked: Bool
    public var allowsPrinting: Bool
    public var allowsCopying: Bool
    public var allowsChanges: Bool
    public var metadata: PDFMetadata
    public var producer: String
    public var created: Date?
    public var modified: Date?
    public var pageSizes: [String]
    public var bookmarks: Int
    public var annotations: Int
    public var formFields: Int
    public var textPages: Int
    public var scannedPages: Int
    public var characters: Int

    /// Reads the report. The file must be readable (scoped access held by the caller).
    public static func read(_ source: PDFSource) throws -> PDFReport {
        guard let raw = PDFDocument(url: source.url) else { throw DocsError.damaged(source.url.lastPathComponent) }
        let locked = raw.isLocked
        let doc = try (locked ? PDFLoader.open(source) : raw)
        if !locked, let pw = source.password, !pw.isEmpty { _ = doc.unlock(withPassword: pw) }
        let attrs = doc.documentAttributes ?? [:]
        var sizes: [String: Int] = [:]
        var order: [String] = []
        var annotations = 0, fields = 0, textPages = 0, scans = 0, chars = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let s = PageGeometry.displaySize(of: page)
            let label = PDFReport.describe(size: s)
            if sizes[label] == nil { order.append(label) }
            sizes[label, default: 0] += 1
            annotations += page.annotations.count
            fields += page.annotations.filter { $0.type == "Widget" }.count
            let text = page.string ?? ""
            let n = text.trimmingCharacters(in: .whitespacesAndNewlines).count
            chars += n
            if n > 0 { textPages += 1 }
            if i < 200, PageAnalyzer.analyze(page).isScan { scans += 1 }
        }
        var bookmarks = 0
        func count(_ o: PDFOutline) {
            for i in 0..<o.numberOfChildren { if let c = o.child(at: i) { bookmarks += 1; count(c) } }
        }
        if let root = doc.outlineRoot { count(root) }
        return PDFReport(
            fileName: source.url.lastPathComponent,
            bytes: DocsOutput.size(source.url),
            pages: doc.pageCount,
            version: "\(doc.majorVersion).\(doc.minorVersion)",
            encrypted: doc.isEncrypted,
            locked: locked,
            allowsPrinting: doc.allowsPrinting,
            allowsCopying: doc.allowsCopying,
            allowsChanges: doc.allowsDocumentChanges,
            metadata: PDFMetadata(doc),
            producer: attrs[PDFDocumentAttribute.producerAttribute] as? String ?? "",
            created: attrs[PDFDocumentAttribute.creationDateAttribute] as? Date,
            modified: attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date,
            pageSizes: order.map { sizes[$0] ?? 0 > 1 ? "\($0) × \(sizes[$0] ?? 0)" : $0 },
            bookmarks: bookmarks,
            annotations: annotations,
            formFields: fields,
            textPages: textPages,
            scannedPages: scans,
            characters: chars
        )
    }

    /// "A4 portrait", "US Letter landscape" or "200 × 300 mm".
    public static func describe(size: CGSize) -> String {
        let portrait = size.height >= size.width
        let short = min(size.width, size.height), long = max(size.width, size.height)
        for paper in PaperSize.allCases where abs(paper.size.width - short) < 3 && abs(paper.size.height - long) < 3 {
            return "\(paper.title) \(portrait ? "portrait" : "landscape")"
        }
        let mm = { (p: CGFloat) in Int((Double(p) / 72 * 25.4).rounded()) }
        return "\(mm(size.width)) × \(mm(size.height)) mm"
    }
}

/// Writes new title, author, subject, keywords and creator, or strips every field.
public struct MetadataOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var metadata = PDFMetadata()
        /// Only fields that aren't empty are written (batch: set the author on many files).
        public var onlyFilled = false
        public var stripAll = false
        public var output = OutputOptions(nameTemplate: "{name}")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { InfoTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        let files = try DocsBatch.each(sources, output: options.output, context: context) { doc, _ in
            let out = DocsBatch.rebuilt(doc)
            if options.stripAll {
                PDFMetadata.strip(out)
            } else if options.onlyFilled {
                var m = PDFMetadata(out)
                let n = options.metadata
                if !n.title.isEmpty { m.title = n.title }
                if !n.author.isEmpty { m.author = n.author }
                if !n.subject.isEmpty { m.subject = n.subject }
                if !n.keywords.isEmpty { m.keywords = n.keywords }
                if !n.creator.isEmpty { m.creator = n.creator }
                m.apply(to: out)
            } else {
                options.metadata.apply(to: out)
            }
            return DocsBatch.Change(document: out)
        }
        let verb = options.stripAll ? "Removed the metadata of" : "Updated the metadata of"
        return DocsResult(files: files, summary: "\(verb) \(files.count.counted("file"))")
    }
}
