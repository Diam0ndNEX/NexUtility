import Foundation
import Testing
import PDFKit
import ImageIO
import UniformTypeIdentifiers
@testable import NexDocs
import NexCore

/// A scratch folder with helpers to make fixtures and run operations into it.
final class DocsSandbox {
    let root: URL
    let out: URL
    let work: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("docs-tests-\(UUID().uuidString)", isDirectory: true)
        out = root.appendingPathComponent("out", isDirectory: true)
        work = root.appendingPathComponent("work", isDirectory: true)
        for d in [root, out, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    var context: JobContext { JobContext(workspace: work) { _ in } }

    func textPDF(_ name: String, pages: Int, bookmarks: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(name)
        try SampleDocs.textPDF(pages: pages, url: url, bookmarks: bookmarks)
        return url
    }

    func scanPDF(_ name: String, pages: Int, pixels: CGSize = CGSize(width: 700, height: 990)) throws -> URL {
        let url = root.appendingPathComponent(name)
        try SampleDocs.scannedPDF(pages: pages, url: url, pixels: pixels)
        return url
    }

    func image(_ name: String, width: Int, height: Int, orientation: Int = 1, text: [String]? = nil) throws -> URL {
        let url = root.appendingPathComponent(name)
        let img = text.flatMap { SampleDocs.textImage($0, width: width, height: height, fontSize: 48) }
            ?? SampleDocs.noisyImage(width: width, height: height, seed: 3)
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(img), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    func run<Op: ToolOperation>(_ op: Op, _ options: Op.Options) async throws -> Op.Output {
        try await DocsOutput.$folderOverride.withValue(out) { try await op.run(options: options, context: context) }
    }
}

func docsPDF(_ url: URL) throws -> PDFDocument { try #require(PDFDocument(url: url)) }
func docsSources(_ urls: URL...) -> [PDFSource] { urls.map { PDFSource(url: $0) } }

@Suite struct PageRangeTests {
    @Test func groupsAndPages() throws {
        #expect(try PageRanges.groups("1-3, 7, 10-end", pageCount: 12) == [[0, 1, 2], [6], [9, 10, 11]])
        #expect(try PageRanges.pages("odd", pageCount: 5) == [0, 2, 4])
        #expect(try PageRanges.pages("even", pageCount: 5) == [1, 3])
        #expect(try PageRanges.pages("all", pageCount: 3) == [0, 1, 2])
        #expect(try PageRanges.pages("-2, 4-", pageCount: 5) == [0, 1, 3, 4])
        #expect(try PageRanges.pages("3-1", pageCount: 5) == [2, 1, 0])
        #expect(try PageRanges.pages("2, 2, 1", pageCount: 5) == [1, 0])
        #expect(try PageRanges.pages("last", pageCount: 5) == [4])
        #expect(PageRanges.describe([0, 1, 2, 6, 8, 9]) == "1-3, 7, 9-10")
    }

    @Test func badRanges() {
        #expect(throws: DocsError.self) { try PageRanges.pages("0", pageCount: 5) }
        #expect(throws: DocsError.self) { try PageRanges.pages("6", pageCount: 5) }
        #expect(throws: DocsError.self) { try PageRanges.pages("abc", pageCount: 5) }
        #expect(throws: DocsError.self) { try PageRanges.pages(" ", pageCount: 5) }
    }

    @Test func nameTemplates() {
        let d = Date(timeIntervalSince1970: 1_781_000_000)
        #expect(NameTemplate.render("{name} part {n}", name: "Report", index: 3, count: 12, ext: "pdf") == "Report part 03.pdf")
        #expect(NameTemplate.render("{name}_{start}-{end}", name: "A", start: 2, end: 5, ext: "pdf") == "A_2-5.pdf")
        #expect(NameTemplate.render("a/b:c", name: "x", ext: "pdf") == "a-b-c.pdf")
        #expect(NameTemplate.render("", name: "Doc", ext: "pdf") == "Doc.pdf")
        #expect(NameTemplate.render("{date}", name: "x", date: d, ext: "pdf").hasPrefix("2026-"))
    }

    @Test func rotationGeometry() {
        let box = CGRect(x: 10, y: 20, width: 100, height: 200)
        #expect(PageGeometry.displaySize(box: box, rotation: 90) == CGSize(width: 200, height: 100))
        for r in [0, 90, 180, 270] {
            let mapped = box.applying(PageGeometry.transform(box: box, rotation: r, scale: 2))
            let size = PageGeometry.displaySize(box: box, rotation: r)
            #expect(abs(mapped.minX) < 0.001 && abs(mapped.minY) < 0.001, "rotation \(r)")
            #expect(abs(mapped.width - size.width * 2) < 0.001 && abs(mapped.height - size.height * 2) < 0.001, "rotation \(r)")
        }
        // 90° clockwise: the page's top-left corner ends up top-right.
        let topLeft = CGPoint(x: 10, y: 220).applying(PageGeometry.transform(box: box, rotation: 90, scale: 1))
        #expect(abs(topLeft.x - 200) < 0.001 && abs(topLeft.y - 100) < 0.001)
        #expect(PageGeometry.normalized(-90) == 270)
        #expect(PageGeometry.normalized(450) == 90)
    }
}

@Suite struct PDFOperationTests {
    @Test func mergeKeepsPagesAndBookmarks() async throws {
        let s = try DocsSandbox()
        let a = try s.textPDF("A.pdf", pages: 2, bookmarks: true)
        let b = try s.textPDF("B.pdf", pages: 3)
        let img = try s.image("C.jpg", width: 300, height: 200)
        var o = MergeOperation.Options()
        o.bookmarkPerFile = true
        let r = try await s.run(MergeOperation(sources: docsSources(a, b, img)), o)
        let merged = try docsPDF(try #require(r.files.first).url)
        #expect(merged.pageCount == 6)
        let root = try #require(merged.outlineRoot)
        #expect(root.numberOfChildren == 3)
        #expect(root.child(at: 0)?.label == "A")
        #expect(root.child(at: 0)?.numberOfChildren == 2) // A's own chapters nested under it
        #expect(root.child(at: 1).flatMap { $0.destination?.page }.map { merged.index(for: $0) } == 2)
        #expect(merged.page(at: 2)?.string?.contains("Page 1") == true)
    }

    @Test func interleaveFrontsAndBacks() async throws {
        let s = try DocsSandbox()
        let fronts = try s.textPDF("F.pdf", pages: 3), backs = try s.textPDF("B.pdf", pages: 3)
        var o = MergeOperation.Options()
        o.interleave = true; o.reverseBacks = true
        let r = try await s.run(MergeOperation(sources: docsSources(fronts, backs)), o)
        let d = try docsPDF(r.files[0].url)
        #expect(d.pageCount == 6)
        // Order: F1, B3, F2, B2, F3, B1
        #expect(d.page(at: 1)?.string?.contains("Page 3") == true)
        #expect(d.page(at: 5)?.string?.contains("Page 1") == true)
    }

    @Test func splitRules() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("Book.pdf", pages: 25, bookmarks: true)
        var o = SplitOperation.Options()
        o.rule = .everyN; o.everyN = 2
        var r = try await s.run(SplitOperation(sources: docsSources(src)), o)
        #expect(r.files.count == 13)
        #expect(r.files.last?.pages == 1)
        #expect(r.files.first?.url.lastPathComponent == "Book part 01.pdf")

        o.rule = .ranges; o.ranges = "1-3, 4-end"
        r = try await s.run(SplitOperation(sources: docsSources(src)), o)
        #expect(r.files.map(\.pages) == [3, 22])

        o.rule = .singlePages
        r = try await s.run(SplitOperation(sources: docsSources(src)), o)
        #expect(r.files.count == 25)

        o.rule = .bookmarks
        r = try await s.run(SplitOperation(sources: docsSources(src)), o)
        #expect(r.files.count == 25)
    }

    @Test func splitBySizeStaysUnderLimit() async throws {
        let s = try DocsSandbox()
        let src = try s.scanPDF("Scan.pdf", pages: 4)
        let pageBytes = DocsOutput.size(src) / 4
        var o = SplitOperation.Options()
        o.rule = .maxSize
        o.maxSizeMB = Double(pageBytes) * 2.3 / 1_000_000
        let r = try await s.run(SplitOperation(sources: docsSources(src)), o)
        #expect(r.files.reduce(0) { $0 + ($1.pages ?? 0) } == 4)
        #expect(r.files.count >= 2)
        for f in r.files where (f.pages ?? 0) > 1 { #expect(f.bytes <= Int64(o.maxSizeMB * 1_000_000)) }
    }

    @Test func rotatePersistsAfterReopen() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("R.pdf", pages: 3)
        var o = RotateOperation.Options()
        o.pages = "1, 3"; o.angle = .left
        let r = try await s.run(RotateOperation(sources: docsSources(src)), o)
        let d = try docsPDF(r.files[0].url)
        #expect(d.page(at: 0)?.rotation == 270)
        #expect(d.page(at: 1)?.rotation == 0)
        #expect(d.page(at: 2)?.rotation == 270)
    }

    @Test func passwordAddAndRemove() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("P.pdf", pages: 2)
        var o = PasswordOperation.Options()
        o.security.openPassword = "open-1"
        o.security.ownerPassword = "owner-2"
        o.security.allowCopying = false
        let r = try await s.run(PasswordOperation(sources: docsSources(src)), o)
        let locked = try docsPDF(r.files[0].url)
        #expect(locked.isLocked)
        #expect(!locked.unlock(withPassword: "wrong"))
        #expect(locked.unlock(withPassword: "open-1"))
        #expect(!locked.allowsCopying)

        // Without the password the job fails cleanly; with it the copy opens freely.
        #expect(throws: DocsError.self) {
            _ = try PDFLoader.open(PDFSource(url: r.files[0].url))
        }
        var remove = PasswordOperation.Options()
        remove.mode = .remove
        let r2 = try await s.run(PasswordOperation(sources: [PDFSource(url: r.files[0].url, password: "owner-2")]), remove)
        let open = try docsPDF(r2.files[0].url)
        #expect(!open.isEncrypted)
        #expect(open.pageCount == 2)
        #expect(open.page(at: 0)?.string?.contains("Page 1") == true)
        // Passwords never reach History or presets.
        let json = String(decoding: try JSONEncoder().encode(o), as: UTF8.self)
        #expect(!json.contains("open-1") && !json.contains("owner-2"))
    }

    @Test func extractAsImagesAndPDF() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("E.pdf", pages: 5)
        var o = ExtractOperation.Options()
        o.pages = "2, 4"; o.mode = .images; o.imageFormat = .png; o.dpi = 72
        let r = try await s.run(ExtractOperation(sources: docsSources(src)), o)
        #expect(r.files.count == 2)
        let size = try #require(ImageLoader.pixelSize(r.files[0].url))
        #expect(abs(size.width - 595) <= 1 && abs(size.height - 842) <= 1)
        o.mode = .onePDF
        let r2 = try await s.run(ExtractOperation(sources: docsSources(src)), o)
        let extracted = try docsPDF(r2.files[0].url)
        #expect(extracted.pageCount == 2)
        #expect(extracted.page(at: 1)?.string?.contains("Page 4") == true)
    }

    @Test func imagesToPDFHonoursOrientationAndGrid() async throws {
        let s = try DocsSandbox()
        // Stored 200×100 with EXIF orientation 6 (rotate 90°): shows as 100×200, portrait.
        let rotated = try s.image("rot.jpg", width: 200, height: 100, orientation: 6)
        let wide = try s.image("wide.jpg", width: 300, height: 150)
        var o = ImagesToPDFOperation.Options()
        o.pageSize = .fitImage; o.marginMM = 0
        let r = try await s.run(ImagesToPDFOperation(images: [rotated, wide]), o)
        let d = try docsPDF(r.files[0].url)
        #expect(d.pageCount == 2)
        let first = try #require(d.page(at: 0)).bounds(for: .mediaBox)
        #expect(first.height > first.width)
        let second = try #require(d.page(at: 1)).bounds(for: .mediaBox)
        #expect(second.width > second.height)

        o.pageSize = .a4; o.perPage = 4
        let r2 = try await s.run(ImagesToPDFOperation(images: [rotated, wide, rotated]), o)
        let grid = try docsPDF(r2.files[0].url)
        #expect(grid.pageCount == 1)
    }

    @Test func compressShrinksScansAndKeepsText() async throws {
        let s = try DocsSandbox()
        let scan = try s.scanPDF("Scan.pdf", pages: 2, pixels: CGSize(width: 1240, height: 1754))
        let text = try s.textPDF("Text.pdf", pages: 2)
        var o = CompressOperation.Options()
        o.level = .custom; o.dpi = 72; o.quality = 0.5; o.skipIfBigger = false
        let r = try await s.run(CompressOperation(sources: docsSources(scan, text)), o)
        #expect(r.files.count == 2)
        #expect(r.files[0].bytes < DocsOutput.size(scan))
        let textOut = try docsPDF(r.files[1].url)
        #expect(textOut.page(at: 1)?.string?.contains("Page 2") == true)
        let firstPage = try #require(textOut.page(at: 0))
        #expect(PageAnalyzer.analyze(firstPage).visibleText > 0)
    }

    @Test func compressTargetSizeReportsClosest() async throws {
        let s = try DocsSandbox()
        let scan = try s.scanPDF("Scan.pdf", pages: 1, pixels: CGSize(width: 1240, height: 1754))
        var o = CompressOperation.Options()
        o.targetMB = 0.001 // impossible: must return the smallest attempt, not fail
        o.skipIfBigger = false
        let r = try await s.run(CompressOperation(sources: docsSources(scan)), o)
        #expect(r.files.count == 1)
        #expect(r.files[0].note?.contains("Closest") == true)
        #expect(CompressOperation.plans(for: o).count > 3)
    }

    @Test func analyzerTellsScansFromText() throws {
        let s = try DocsSandbox()
        let scan = try docsPDF(try s.scanPDF("S.pdf", pages: 1))
        let text = try docsPDF(try s.textPDF("T.pdf", pages: 1))
        let a = PageAnalyzer.analyze(try #require(scan.page(at: 0)))
        let b = PageAnalyzer.analyze(try #require(text.page(at: 0)))
        #expect(a.isScan && !a.hasText && a.largestImagePixels == 700 * 990)
        #expect(!b.isScan && b.hasText)
    }

    @Test func stampNumbersAndWatermark() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("N.pdf", pages: 3, bookmarks: true)
        var o = StampOperation.Options()
        o.watermark = true; o.watermarkText = "SAMPLE"
        let r = try await s.run(StampOperation(sources: docsSources(src)), o)
        let d = try docsPDF(r.files[0].url)
        #expect(d.pageCount == 3)
        #expect(d.page(at: 2)?.string?.contains("Page 3 of 3") == true)
        #expect(d.page(at: 0)?.string?.contains("SAMPLE") == true)
        #expect(d.page(at: 0)?.string?.contains("Page 1") == true) // original text still selectable
        #expect(d.outlineRoot?.numberOfChildren == 3)

        o.watermark = false; o.skipFirst = true; o.format = .plain
        let r2 = try await s.run(StampOperation(sources: docsSources(src)), o)
        let d2 = try docsPDF(r2.files[0].url)
        #expect(d2.page(at: 1)?.string?.contains("1") == true)
        #expect(d2.page(at: 0)?.string?.contains("Page 1 of") == false)
    }

    @Test func nUpAndCrop() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("U.pdf", pages: 5)
        var o = NUpOperation.Options()
        o.perSheet = 4
        let r = try await s.run(NUpOperation(sources: docsSources(src)), o)
        let sheets = try docsPDF(r.files[0].url)
        #expect(sheets.pageCount == 2)

        let c = try await s.run(CropOperation(sources: docsSources(src)), CropOperation.Options())
        let cropped = try docsPDF(c.files[0].url)
        let page = try #require(cropped.page(at: 0))
        let crop = page.bounds(for: .cropBox), media = page.bounds(for: .mediaBox)
        #expect(crop.width < media.width - 50 && crop.height < media.height - 50)
        #expect(page.string?.contains("Page 1") == true)
    }

    @Test func metadataAndFlatten() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("M.pdf", pages: 1)
        var o = MetadataOperation.Options()
        o.metadata.title = "Annual Report"; o.metadata.author = "Finance"; o.metadata.keywords = "2026, report"
        let r = try await s.run(MetadataOperation(sources: docsSources(src)), o)
        let written = try docsPDF(r.files[0].url)
        let m = PDFMetadata(written)
        #expect(m.title == "Annual Report" && m.author == "Finance" && m.keywordList == ["2026", "report"])
        o.stripAll = true
        let r2 = try await s.run(MetadataOperation(sources: [PDFSource(url: r.files[0].url)]), o)
        let stripped = try docsPDF(r2.files[0].url)
        #expect(PDFMetadata(stripped).title.isEmpty)

        // Flatten: an annotation becomes page content.
        let d = try docsPDF(src)
        let note = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 200, height: 40), forType: .freeText, withProperties: nil)
        note.contents = "Flattened note"
        d.page(at: 0)?.addAnnotation(note)
        let annotated = s.root.appendingPathComponent("Annotated.pdf")
        #expect(d.write(to: annotated))
        let f = try await s.run(FlattenOperation(sources: docsSources(annotated)), FlattenOperation.Options())
        let flat = try docsPDF(f.files[0].url)
        #expect(flat.page(at: 0)?.annotations.isEmpty == true)
    }

    @Test func workbenchAssemblesInOrder() throws {
        let s = try DocsSandbox()
        let a = try s.textPDF("W.pdf", pages: 3)
        let pages = [WorkbenchPage(.pdf(file: 0, page: 2), rotation: 90),
                     WorkbenchPage(.blank(width: 300, height: 400)),
                     WorkbenchPage(.pdf(file: 0, page: 0))]
        let d = try WorkbenchOperation(files: docsSources(a), pages: pages).assemble(context: nil)
        #expect(d.pageCount == 3)
        #expect(d.page(at: 0)?.rotation == 90)
        #expect(d.page(at: 0)?.string?.contains("Page 3") == true)
        #expect(d.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 300, height: 400))
    }

    @Test func damagedFileFailsCleanly() throws {
        let s = try DocsSandbox()
        let bad = s.root.appendingPathComponent("bad.pdf")
        try Data("%PDF-1.7 this is not really a pdf".utf8).write(to: bad)
        #expect(throws: DocsError.self) { _ = try PDFLoader.open(PDFSource(url: bad)) }
        #expect(PDFLoader.status(of: bad) == .damaged)
    }
}

@Suite struct OCRTests {
    @Test func searchablePDFFromPhoto() async throws {
        let s = try DocsSandbox()
        let photo = try s.image("letter.jpg", width: 1400, height: 1000,
                                text: ["Invoice Number 4711", "NexUtility Documents"])
        var o = OCROperation.Options()
        o.plainText = true
        let r = try await s.run(OCROperation(sources: docsSources(photo)), o)
        let text = try #require(r.text)
        #expect(text.contains("4711"))
        #expect(text.localizedCaseInsensitiveContains("Invoice"))
        let pdf = try docsPDF(try #require(r.files.first { $0.url.pathExtension == "pdf" }).url)
        let found = pdf.findString("Invoice", withOptions: .caseInsensitive)
        #expect(!found.isEmpty)
        // The hit box sits in the upper part of the page, where the line was drawn.
        let page = try #require(pdf.page(at: 0))
        let pageMid = page.bounds(for: .mediaBox).midY
        if let bounds = found.first?.bounds(for: page) {
            #expect(bounds.midY > pageMid)
        }
        #expect(r.files.contains { $0.url.pathExtension == "txt" })
    }

    @Test func pagesWithTextAreKept() async throws {
        let s = try DocsSandbox()
        let src = try s.textPDF("T.pdf", pages: 2)
        let r = try await s.run(OCROperation(sources: docsSources(src)), OCROperation.Options())
        #expect(r.details.contains { $0.contains("already had text") })
        let kept = try docsPDF(r.files[0].url)
        #expect(kept.page(at: 1)?.string?.contains("Page 2") == true)
    }

    @Test func markdownTableAndCSV() {
        #expect(OCREngine.markdownTable([["A", "B"], ["1", "2|3"]]) == "| A | B |\n| --- | --- |\n| 1 | 2\\|3 |")
        #expect(OCREngine.csv([["a,b", "c\"d"], ["1", "2"]]) == "\"a,b\",\"c\"\"d\"\n1,2\n")
    }
}
<<<<<<< HEAD

@Suite struct BatchRenameTests {
    private func item(_ name: String, taken: Date? = nil) -> RenameItem {
        RenameItem(url: URL(fileURLWithPath: "/tmp/x/\(name)"), modified: Date(timeIntervalSince1970: 0), taken: taken)
    }

    @Test func rulesApplyInOrder() {
        let items = [item("IMG_0001.JPG"), item("IMG_0002.JPG")]
        let names = BatchRename.newNames(items, rules: [
            .replace(find: "img_", with: "Trip ", caseSensitive: false),
            .number(start: 1, step: 1, padding: 3, atStart: false, separator: "-"),
            .changeExtension("jpg"),
        ])
        #expect(names == ["Trip 0001-001.jpg", "Trip 0002-002.jpg"])
        #expect(BatchRename.newNames([item("Café Über.txt")], rules: [.transliterate]) == ["Cafe Uber.txt"])
        #expect(BatchRename.newNames([item("a  b .txt")], rules: [.trim, .changeCase(.upper)]) == ["A B.txt"])
        #expect(BatchRename.newNames([item("report-2024.pdf")], rules: [.regex(pattern: "(\\d{4})", template: "[$1]")]) == ["report-[2024].pdf"])
        let taken = ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z")!
        let photo = BatchRename.newNames([item("IMG_1.HEIC", taken: taken)], rules: BatchRenameTool.presets[0].1.rules)
        #expect(photo.first?.hasSuffix("_001.HEIC") == true)
        #expect(photo.first?.hasPrefix("2026-12-") == true)
    }

    @Test func conflictsAreFound() {
        let items = [item("a.txt"), item("b.txt")]
        let names = BatchRename.newNames(items, rules: [.regex(pattern: ".*", template: "same")])
        #expect(BatchRename.conflicts(items, newNames: names, existing: []) == [0, 1])
        #expect(BatchRename.conflicts([item("a.txt")], newNames: ["c.txt"], existing: ["c.txt"]) == [0])
        #expect(BatchRename.conflicts([item("a.txt"), item("b.txt")], newNames: ["b.txt", "a.txt"], existing: ["a.txt", "b.txt"]).isEmpty)
    }

    @Test func renameSwapsAndUndoes() async throws {
        let s = try DocsSandbox()
        let folder = s.root.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in ["a.txt", "b.txt", "c.txt"] { try Data(n.utf8).write(to: folder.appendingPathComponent(n)) }
        let items = ["a.txt", "b.txt"].map { RenameItem(url: folder.appendingPathComponent($0)) }
        var o = BatchRenameOperation.Options()
        o.rules = [.regex(pattern: "^a$", template: "TMP"), .regex(pattern: "^b$", template: "a"), .regex(pattern: "^TMP$", template: "b")]
        let record = try await BatchRenameOperation(folder: folder, items: items).run(options: o, context: s.context)
        #expect(record.renamed.count == 2)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "b.txt")
        #expect(try String(contentsOf: folder.appendingPathComponent("b.txt"), encoding: .utf8) == "a.txt")
        #expect(try BatchRenameOperation.undo(record, folder: folder) == 2)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "a.txt")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(left == ["a.txt", "b.txt", "c.txt"])
    }
}
=======
>>>>>>> origin/main
