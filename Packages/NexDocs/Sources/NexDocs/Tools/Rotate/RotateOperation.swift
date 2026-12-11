import Foundation
import PDFKit
import NexCore

/// Turns chosen pages of one or many PDFs.
public struct RotateOperation: ToolOperation {
    public enum Angle: Int, Codable, Sendable, CaseIterable, Identifiable {
        case right = 90, half = 180, left = 270
        public var id: Int { rawValue }
        public var title: String {
            switch self {
            case .right: "90° Right"
            case .half: "180°"
            case .left: "90° Left"
            }
        }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var angle: Angle = .right
        public var pages = "all"
        public var output = OutputOptions(nameTemplate: "{name} rotated")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { RotateTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        var turned = 0
        let files = try DocsBatch.each(sources, output: options.output, context: context) { doc, _ in
            let pages = Set(try PageRanges.pages(options.pages, pageCount: doc.pageCount))
            turned += pages.count
            let out = DocsBatch.rebuilt(doc) { pages.contains($0) ? options.angle.rawValue : 0 }
            return DocsBatch.Change(document: out)
        }
        return DocsResult(files: files, summary: "Rotated \(turned.counted("page")) in \(files.count.counted("file"))")
    }
}
