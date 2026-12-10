import Foundation
import PDFKit
import NexCore

/// How a PDF is cut into files.
public enum SplitRule: String, Codable, Sendable, CaseIterable, Identifiable {
    case everyN, ranges, bookmarks, maxSize, singlePages
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .everyN: "Every N Pages"
        case .ranges: "By Page Ranges"
        case .bookmarks: "By Bookmarks"
        case .maxSize: "By File Size"
        case .singlePages: "Single Pages"
        }
    }
}

/// Splits one or many PDFs with the same rule.
public struct SplitOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var rule: SplitRule = .everyN
        public var everyN = 2
        /// One file per comma-separated part: "1-3, 4-10, 11-end".
        public var ranges = "1-3, 4-end"
        public var maxSizeMB = 5.0
        public var keepBookmarks = true
        public var output = OutputOptions(nameTemplate: "{name} part {n}")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { SplitTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    /// Page groups (0-based) for a document, by rule.
    public static func groups(for doc: PDFDocument, options: Options) throws -> [[Int]] {
        let count = doc.pageCount
        switch options.rule {
        case .singlePages:
            return (0..<count).map { [$0] }
        case .everyN:
            let n = max(options.everyN, 1)
            return stride(from: 0, to: count, by: n).map { Array($0..<min($0 + n, count)) }
        case .ranges:
            return try PageRanges.groups(options.ranges, pageCount: count)
        case .bookmarks:
            guard let root = doc.outlineRoot, root.numberOfChildren > 0 else {
                throw DocsError.nothingToDo("This PDF has no bookmarks to split by.")
            }
            var starts: [Int] = []
            for i in 0..<root.numberOfChildren {
                if let page = root.child(at: i)?.destination?.page { starts.append(doc.index(for: page)) }
            }
            starts = Array(Set(starts.filter { $0 >= 0 && $0 < count })).sorted()
            if starts.first != 0 { starts.insert(0, at: 0) }
            return starts.enumerated().map { i, s in Array(s..<(i + 1 < starts.count ? starts[i + 1] : count)) }
        case .maxSize:
            return [] // decided while writing (needs real sizes)
        }
    }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add a PDF to split.") }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }
        var files: [DocsResultFile] = []
        for (fi, source) in sources.enumerated() {
            try context.checkCancellation()
            let doc = try PDFLoader.open(source)
            let progress: (Double, String) -> Void = { f, m in
                context.report((Double(fi) + f) / Double(sources.count), m)
            }
            if options.rule == .maxSize {
                files += try splitBySize(doc, source: source, options: options, context: context, progress: progress)
            } else {
                let groups = try Self.groups(for: doc, options: options).filter { !$0.isEmpty }
                for (gi, group) in groups.enumerated() {
                    try context.checkCancellation()
                    progress(Double(gi) / Double(groups.count), "\(source.url.lastPathComponent): part \(gi + 1) of \(groups.count)")
                    files.append(try write(group, of: doc, source: source, index: gi + 1, count: groups.count,
                                           options: options, context: context))
                }
            }
        }
        let n = sources.count
        return DocsResult(files: files, summary: "Split \(n.counted("PDF")) into \(files.count.counted("file"))")
    }

    private func write(_ pages: [Int], of doc: PDFDocument, source: PDFSource, index: Int, count: Int,
                       options: Options, context: JobContext) throws -> DocsResultFile {
        let a = PDFAssembler()
        let map = a.append(doc, pages: pages)
        a.copyAttributes(of: doc)
        if options.keepBookmarks { a.copyOutline(of: doc, pageMap: map) }
        let out = a.finish()
        let template = options.rule == .singlePages && options.output.nameTemplate == Options().output.nameTemplate
            ? "{name} page {page}" : options.output.nameTemplate
        let name = NameTemplate.render(template, name: source.baseName, index: index, count: count,
                                       start: (pages.first ?? 0) + 1, end: (pages.last ?? 0) + 1, ext: "pdf")
        let temp = try PDFWriter.write(out, name: name, in: context.workspace)
        let saved = try DocsOutput.deliver(temp, name: name, original: nil, options: options.output, context: context)
        return DocsResultFile(url: saved, pages: out.pageCount)
    }

    /// Greedy: estimate each page's share from single-page files, then check each part and back off.
    private func splitBySize(_ doc: PDFDocument, source: PDFSource, options: Options, context: JobContext,
                             progress: (Double, String) -> Void) throws -> [DocsResultFile] {
        let limit = Int64(max(options.maxSizeMB, 0.05) * 1_000_000)
        var estimates: [Int64] = []
        for i in 0..<doc.pageCount {
            try context.checkCancellation()
            let a = PDFAssembler()
            a.append(doc, pages: [i])
            estimates.append(Int64(a.finish().dataRepresentation()?.count ?? 0))
            progress(Double(i) / Double(doc.pageCount) * 0.5, "Measuring page \(i + 1)")
        }
        // A one-page file carries the document overhead once; take the smallest page as that overhead.
        let overhead = max((estimates.min() ?? 0) / 4, 0)
        var groups: [[Int]] = []
        var current: [Int] = []
        var size: Int64 = overhead
        for i in 0..<doc.pageCount {
            let add = max(estimates[i] - overhead, 1)
            if !current.isEmpty, size + add > limit {
                groups.append(current); current = []; size = overhead
            }
            current.append(i); size += add
        }
        if !current.isEmpty { groups.append(current) }

        // Verify real sizes and move pages to the next part while a part is too big.
        var verified: [[Int]] = []
        var queue = groups
        while !queue.isEmpty {
            try context.checkCancellation()
            var g = queue.removeFirst()
            var carry: [Int] = []
            while g.count > 1 {
                let a = PDFAssembler()
                a.append(doc, pages: g)
                let bytes = Int64(a.finish().dataRepresentation()?.count ?? 0)
                if bytes <= limit { break }
                carry.insert(g.removeLast(), at: 0)
            }
            verified.append(g)
            if !carry.isEmpty {
                if queue.isEmpty { queue.append(carry) } else { queue[0] = carry + queue[0] }
            }
        }
        var files: [DocsResultFile] = []
        for (gi, g) in verified.enumerated() {
            progress(0.5 + Double(gi) / Double(verified.count) * 0.5, "Part \(gi + 1) of \(verified.count)")
            var file = try write(g, of: doc, source: source, index: gi + 1, count: verified.count, options: options, context: context)
            if file.bytes > limit {
                file = DocsResultFile(url: file.url, pages: file.pages, bytes: file.bytes, note: "One page alone is larger than the limit")
            }
            files.append(file)
        }
        return files
    }
}
