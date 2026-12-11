import Foundation
import PDFKit
import NexCore

/// Burns annotations and filled-in form fields into the pages, so they look the same everywhere and can't be edited.
public struct FlattenOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var output = OutputOptions(nameTemplate: "{name} flattened")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { FlattenTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        var total = 0
        let files = try DocsBatch.each(sources, output: options.output, context: context) { doc, _ in
            let count = (0..<doc.pageCount).reduce(0) { $0 + (doc.page(at: $1)?.annotations.count ?? 0) }
            total += count
            var save = PDFSaveOptions()
            save.flattenAnnotations = true
            return DocsBatch.Change(document: DocsBatch.rebuilt(doc), save: save,
                                    note: count == 0 ? "Had nothing to flatten" : "\(count.counted("annotation")) flattened")
        }
        return DocsResult(files: files, summary: "Flattened \(total.counted("annotation")) in \(files.count.counted("file"))")
    }
}
