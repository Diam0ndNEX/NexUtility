import AppIntents
import Foundation
import UniformTypeIdentifiers
import NexCore

// Shortcuts actions of the Documents group. Inputs arrive as IntentFiles, are copied into a private temp
// folder, run through the same operations as the app, and come back as files for the next action.

enum IntentRunner {
    /// Copies the files Shortcuts passed in, runs `body` with results going to a temp folder.
    static func run<T>(_ files: [IntentFile], _ body: ([URL], JobContext) async throws -> T) async throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NexShortcuts-\(UUID().uuidString)", isDirectory: true)
        let inputs = root.appendingPathComponent("in", isDirectory: true)
        let outputs = root.appendingPathComponent("out", isDirectory: true)
        let work = root.appendingPathComponent("work", isDirectory: true)
        for d in [inputs, outputs, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        var urls: [URL] = []
        for (i, file) in files.enumerated() {
            let name = NameTemplate.sanitize(file.filename.isEmpty ? "File \(i + 1)" : file.filename, fallback: "File \(i + 1)")
            var url = NexPaths.uniqueURL(in: inputs, fileName: name)
            if url.pathExtension.isEmpty, let ext = file.type?.preferredFilenameExtension { url.appendPathExtension(ext) }
            if let source = file.fileURL {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: source, to: url)
            } else {
                try file.data.write(to: url)
            }
            urls.append(url)
        }
        let context = JobContext(workspace: work) { _ in }
        return try await DocsOutput.$folderOverride.withValue(outputs) {
            try await body(urls, context)
        }
    }

    static func files(_ result: DocsResult) -> [IntentFile] {
        result.files.map { IntentFile(fileURL: $0.url, filename: $0.url.lastPathComponent, type: UTType(filenameExtension: $0.url.pathExtension)) }
    }

    static func first(_ result: DocsResult) throws -> IntentFile {
        guard let f = files(result).first else { throw DocsError.nothingToDo(result.summary) }
        return f
    }
}

// MARK: - Enums

enum SplitRuleOption: String, AppEnum {
    case everyN, ranges, bookmarks, maxSize, singlePages
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Split Rule"
    static let caseDisplayRepresentations: [SplitRuleOption: DisplayRepresentation] = [
        .everyN: "Every N Pages", .ranges: "By Page Ranges", .bookmarks: "By Bookmarks",
        .maxSize: "By File Size", .singlePages: "Single Pages",
    ]
}

public enum CompressLevelOption: String, AppEnum {
    case light, balanced, strong
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Compression Level"
    public static let caseDisplayRepresentations: [CompressLevelOption: DisplayRepresentation] = [
        .light: "Light", .balanced: "Balanced", .strong: "Strong",
    ]
}

public enum PaperOption: String, AppEnum {
    case a4, letter, legal, a5, a3, fitImage
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page Size"
    public static let caseDisplayRepresentations: [PaperOption: DisplayRepresentation] = [
        .a4: "A4", .letter: "US Letter", .legal: "US Legal", .a5: "A5", .a3: "A3", .fitImage: "Fit to Image",
    ]
}

enum RotationOption: String, AppEnum {
    case right, half, left
    var degrees: Int { self == .right ? 90 : self == .half ? 180 : 270 }
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Rotation"
    static let caseDisplayRepresentations: [RotationOption: DisplayRepresentation] = [
        .right: "90° Right", .half: "180°", .left: "90° Left",
    ]
}

// MARK: - Intents

public struct MergePDFsIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Merge PDFs"
    public static let description = IntentDescription("Combines PDFs and images into one PDF, in the order given.")

    @Parameter(title: "Files", supportedContentTypes: [.pdf, .image])
    var files: [IntentFile]

    @Parameter(title: "Bookmark per File", default: true)
    var bookmarks: Bool

    public static var parameterSummary: some ParameterSummary { Summary("Merge \(\.$files)") { \.$bookmarks } }

    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = MergeOperation.Options()
            o.bookmarkPerFile = bookmarks
            return try await MergeOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: try IntentRunner.first(result))
    }
}

struct SplitPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Split PDF"
    static let description = IntentDescription("Cuts a PDF into several PDFs.")

    @Parameter(title: "PDF", supportedContentTypes: [.pdf])
    var file: IntentFile

    @Parameter(title: "Rule", default: .everyN)
    var rule: SplitRuleOption

    @Parameter(title: "Pages per File", default: 1)
    var everyN: Int

    @Parameter(title: "Ranges", description: "One file per part, for example 1-3, 4-end", default: "1-3, 4-end")
    var ranges: String

    @Parameter(title: "Max Size (MB)", default: 10)
    var maxMB: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Split \(\.$file) \(\.$rule)") {
            \.$everyN
            \.$ranges
            \.$maxMB
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run([file]) { urls, ctx in
            var o = SplitOperation.Options()
            o.rule = SplitRule(rawValue: rule.rawValue) ?? .everyN
            o.everyN = max(everyN, 1)
            o.ranges = ranges
            o.maxSizeMB = maxMB
            return try await SplitOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

struct ExtractPagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Extract PDF Pages"
    static let description = IntentDescription("Takes chosen pages out of a PDF, as a new PDF or as PNG images.")

    @Parameter(title: "PDF", supportedContentTypes: [.pdf])
    var file: IntentFile

    @Parameter(title: "Pages", description: "For example 1-3, 7, 10-end, odd, even, all", default: "1")
    var pages: String

    @Parameter(title: "As Images", default: false)
    var asImages: Bool

    @Parameter(title: "Resolution (DPI)", default: 150)
    var dpi: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Extract pages \(\.$pages) from \(\.$file)") {
            \.$asImages
            \.$dpi
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run([file]) { urls, ctx in
            var o = ExtractOperation.Options()
            o.pages = pages
            o.mode = asImages ? .images : .onePDF
            o.dpi = Double(min(max(dpi, 36), 600))
            return try await ExtractOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

public struct CompressPDFIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Compress PDF"
    public static let description = IntentDescription("Makes PDFs smaller while keeping their text.")

    @Parameter(title: "PDFs", supportedContentTypes: [.pdf])
    var files: [IntentFile]

    @Parameter(title: "Level", default: .balanced)
    var level: CompressLevelOption

    @Parameter(title: "Target Size (MB)", description: "0 = no target", default: 0)
    var targetMB: Double

    public static var parameterSummary: some ParameterSummary { Summary("Compress \(\.$files) \(\.$level)") { \.$targetMB } }

    public func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = CompressOperation.Options()
            o.level = CompressOperation.Level(rawValue: level.rawValue) ?? .balanced
            o.targetMB = max(targetMB, 0)
            o.skipIfBigger = false
            return try await CompressOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

public struct ImagesToPDFIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Make PDF from Images"
    public static let description = IntentDescription("Turns photos and images into one PDF.")

    @Parameter(title: "Images", supportedContentTypes: [.image])
    var images: [IntentFile]

    @Parameter(title: "Page Size", default: .a4)
    var pageSize: PaperOption

    @Parameter(title: "Images per Page", description: "1, 2, 4, 6 or 9", default: 1)
    var perPage: Int

    @Parameter(title: "Margin (mm)", default: 10)
    var marginMM: Double

    public static var parameterSummary: some ParameterSummary {
        Summary("Make a PDF from \(\.$images)") {
            \.$pageSize
            \.$perPage
            \.$marginMM
        }
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let result = try await IntentRunner.run(images) { urls, ctx in
            var o = ImagesToPDFOperation.Options()
            o.pageSize = ImagesToPDFOperation.PageSizeChoice(rawValue: pageSize.rawValue) ?? .a4
            o.perPage = [1, 2, 4, 6, 9].last { $0 <= perPage } ?? 1
            o.marginMM = max(marginMM, 0)
            return try await ImagesToPDFOperation(images: urls).run(options: o, context: ctx)
        }
        return .result(value: try IntentRunner.first(result))
    }
}

public struct OCRToTextIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Recognize Text in Document"
    public static let description = IntentDescription("Reads the text of scanned PDFs or photos on this device and returns it.")

    @Parameter(title: "Scans or Photos", supportedContentTypes: [.pdf, .image])
    var files: [IntentFile]

    public static var parameterSummary: some ParameterSummary { Summary("Recognize text in \(\.$files)") }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = OCROperation.Options()
            o.searchablePDF = false
            o.plainText = true
            o.skipPagesWithText = true
            return try await OCROperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: result.text ?? "")
    }
}

struct MakeSearchablePDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Searchable PDF"
    static let description = IntentDescription("Adds an invisible text layer to scans so they can be searched and copied.")

    @Parameter(title: "Scans or Photos", supportedContentTypes: [.pdf, .image])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Make \(\.$files) searchable") }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            try await OCROperation(sources: urls.map { PDFSource(url: $0) }).run(options: OCROperation.Options(), context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

struct RotatePDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Rotate PDF Pages"
    static let description = IntentDescription("Turns all or chosen pages of PDFs.")

    @Parameter(title: "PDFs", supportedContentTypes: [.pdf])
    var files: [IntentFile]

    @Parameter(title: "Rotation", default: .right)
    var rotation: RotationOption

    @Parameter(title: "Pages", default: "all")
    var pages: String

    static var parameterSummary: some ParameterSummary { Summary("Rotate \(\.$files) \(\.$rotation)") { \.$pages } }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = RotateOperation.Options()
            o.angle = RotateOperation.Angle(rawValue: rotation.degrees) ?? .right
            o.pages = pages
            return try await RotateOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

struct ProtectPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Add PDF Password"
    static let description = IntentDescription("Protects PDFs with a password.")

    @Parameter(title: "PDFs", supportedContentTypes: [.pdf])
    var files: [IntentFile]

    @Parameter(title: "Password")
    var password: String

    static var parameterSummary: some ParameterSummary { Summary("Protect \(\.$files) with \(\.$password)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = PasswordOperation.Options()
            o.mode = .add
            o.security.openPassword = password
            return try await PasswordOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}

struct UnlockPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove PDF Password"
    static let description = IntentDescription("Saves a copy of a protected PDF that opens without a password.")

    @Parameter(title: "PDF", supportedContentTypes: [.pdf])
    var file: IntentFile

    @Parameter(title: "Password")
    var password: String

    static var parameterSummary: some ParameterSummary { Summary("Remove the password \(\.$password) from \(\.$file)") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let result = try await IntentRunner.run([file]) { urls, ctx in
            var o = PasswordOperation.Options()
            o.mode = .remove
            o.output.nameTemplate = "{name} unlocked"
            return try await PasswordOperation(sources: urls.map { PDFSource(url: $0, password: password) }).run(options: o, context: ctx)
        }
        return .result(value: try IntentRunner.first(result))
    }
}

struct AddPageNumbersIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Page Numbers to PDF"
    static let description = IntentDescription("Numbers every page (\"Page 1 of 10\").")

    @Parameter(title: "PDFs", supportedContentTypes: [.pdf])
    var files: [IntentFile]

    @Parameter(title: "Skip First Page", default: false)
    var skipFirst: Bool

    static var parameterSummary: some ParameterSummary { Summary("Add page numbers to \(\.$files)") { \.$skipFirst } }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let result = try await IntentRunner.run(files) { urls, ctx in
            var o = StampOperation.Options()
            o.skipFirst = skipFirst
            return try await StampOperation(sources: urls.map { PDFSource(url: $0) }).run(options: o, context: ctx)
        }
        return .result(value: IntentRunner.files(result))
    }
}
