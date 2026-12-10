import Foundation
import PDFKit
import CoreGraphics
import NexCore

/// A PDF the user picked, with the password typed for it when it is encrypted.
public struct PDFSource: Codable, Sendable, Hashable, Identifiable {
    public var url: URL
    public var password: String?
    public var id: URL { url }
    public init(url: URL, password: String? = nil) { self.url = url; self.password = password }
    /// File name without extension.
    public var baseName: String { url.deletingPathExtension().lastPathComponent }
}

/// Errors of the document tools, in plain words.
public enum DocsError: LocalizedError, Equatable, Sendable {
    case damaged(String)
    case needsPassword(String)
    case wrongPassword(String)
    case noPages(String)
    case unreadableImage(String)
    case writeFailed(String)
    case badRange(String)
    case nothingToDo(String)

    public var errorDescription: String? {
        switch self {
        case .damaged(let n): "\(n) is not a PDF or is too damaged to open."
        case .needsPassword(let n): "\(n) is protected. Enter its password first."
        case .wrongPassword(let n): "The password for \(n) is not correct."
        case .noPages(let n): "\(n) has no pages."
        case .unreadableImage(let n): "\(n) could not be read as an image."
        case .writeFailed(let n): "Could not save \(n)."
        case .badRange(let m): m
        case .nothingToDo(let m): m
        }
    }
}

/// What a quick look at a PDF tells the UI before the user runs anything.
public enum PDFStatus: Equatable, Sendable {
    case ok(pages: Int)
    case locked
    case damaged
}

public enum PDFLoader {
    /// Checks a file without unlocking it (for the file list: lock icon, page count).
    public static func status(of url: URL) -> PDFStatus {
        SecurityScoped.access(url) {
            guard let doc = PDFDocument(url: url) else { return .damaged }
            if doc.isLocked { return .locked }
            return .ok(pages: doc.pageCount)
        }
    }

    /// Page count (after unlocking with `password` when needed); 0 when it can't be opened.
    public static func pageCount(_ url: URL, password: String?) -> Int {
        SecurityScoped.access(url) {
            guard let doc = PDFDocument(url: url) else { return 0 }
            if doc.isLocked { guard let password, doc.unlock(withPassword: password) else { return 0 } }
            return doc.pageCount
        }
    }

    /// True when `password` opens the file.
    public static func check(_ url: URL, password: String) -> Bool {
        SecurityScoped.access(url) {
            guard let doc = PDFDocument(url: url) else { return false }
            return !doc.isLocked || doc.unlock(withPassword: password)
        }
    }

    /// Opens and unlocks a PDF. Keep security-scoped access open while the document is in use
    /// (PDFKit reads pages lazily): use `ScopedAccess`.
    public static func open(_ source: PDFSource) throws -> PDFDocument {
        let name = source.url.lastPathComponent
        guard let doc = PDFDocument(url: source.url) else {
            if let repaired = PDFRepair.rewrite(source.url, password: source.password) { return repaired }
            throw DocsError.damaged(name)
        }
        if doc.isLocked {
            guard let pw = source.password, !pw.isEmpty else { throw DocsError.needsPassword(name) }
            guard doc.unlock(withPassword: pw) else { throw DocsError.wrongPassword(name) }
        } else if doc.isEncrypted, let pw = source.password, !pw.isEmpty {
            // An owner password lifts copy/print/edit restrictions.
            _ = doc.unlock(withPassword: pw)
        }
        guard doc.pageCount > 0 else { throw DocsError.noPages(name) }
        return doc
    }
}

/// Last resort for files PDFKit refuses: redraw every page Core Graphics can still read.
enum PDFRepair {
    static func rewrite(_ url: URL, password: String?) -> PDFDocument? {
        guard let cg = CGPDFDocument(url as CFURL) else { return nil }
        if cg.isEncrypted, !cg.isUnlocked {
            guard let pw = password, cg.unlockWithPassword(pw) else { return nil }
        }
        guard cg.numberOfPages > 0 else { return nil }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return nil }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        var drawn = 0
        for i in 1...cg.numberOfPages {
            guard let page = cg.page(at: i) else { continue }
            let rect = page.getBoxRect(.cropBox)
            PDFCanvas.beginPage(ctx, size: PageGeometry.displaySize(box: rect, rotation: Int(page.rotationAngle)))
            PageGeometry.draw(page, box: rect, rotation: Int(page.rotationAngle), scale: 1, in: ctx)
            ctx.endPDFPage()
            drawn += 1
        }
        ctx.closePDF()
        guard drawn > 0 else { return nil }
        NexLog.info("docs", "repaired \(url.lastPathComponent) by redrawing \(drawn) page(s)")
        return PDFDocument(data: data as Data)
    }
}

/// Holds security-scoped access to picked files for the whole job (PDFKit reads lazily).
public final class ScopedAccess: @unchecked Sendable {
    private var started: [URL] = []
    public init(_ urls: [URL]) {
        for url in urls where url.startAccessingSecurityScopedResource() { started.append(url) }
        for url in urls { Self.ensureLocal(url) }
    }

    /// iCloud Drive files may not be on the device yet. A coordinated read waits until iCloud
    /// has downloaded the file; local files return at once. Call off the main thread.
    public static func ensureLocal(_ url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { _ in }
    }
    public func stop() {
        for url in started { url.stopAccessingSecurityScopedResource() }
        started = []
    }
    deinit { stop() }
}

/// Rotation, boxes and drawing of pages with Core Graphics (no UIKit, so it runs anywhere).
public enum PageGeometry {
    /// 0, 90, 180 or 270.
    public static func normalized(_ rotation: Int) -> Int {
        let r = ((rotation % 360) + 360) % 360
        return (r / 90) * 90
    }

    /// Size of the page as it is shown (rotation applied).
    public static func displaySize(box: CGRect, rotation: Int) -> CGSize {
        let r = normalized(rotation)
        return r == 90 || r == 270 ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Maps page space (the box) to an upright output space starting at 0,0 (y up), scaled.
    public static func transform(box: CGRect, rotation: Int, scale: CGFloat) -> CGAffineTransform {
        let w = box.width, h = box.height
        let move = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        let turn: CGAffineTransform
        let offset: CGAffineTransform
        switch normalized(rotation) {
        case 90:
            turn = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
            offset = CGAffineTransform(translationX: 0, y: w)
        case 180:
            turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
            offset = CGAffineTransform(translationX: w, y: h)
        case 270:
            turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
            offset = CGAffineTransform(translationX: h, y: 0)
        default:
            turn = .identity
            offset = .identity
        }
        return move.concatenating(turn).concatenating(offset).concatenating(CGAffineTransform(scaleX: scale, y: scale))
    }

    /// Draws a page upright at `scale` into the current coordinate space (origin bottom-left).
    public static func draw(_ page: CGPDFPage, box: CGRect, rotation: Int, scale: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.concatenate(transform(box: box, rotation: rotation, scale: scale))
        ctx.clip(to: box)
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }

    /// Draws a PDFKit page (its current rotation and crop box) upright into `rect` of the context, fitted.
    public static func draw(_ page: PDFPage, into rect: CGRect, in ctx: CGContext) {
        guard let ref = page.pageRef else { return }
        let box = page.bounds(for: .cropBox)
        let size = displaySize(box: box, rotation: page.rotation)
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        ctx.saveGState()
        ctx.translateBy(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2)
        draw(ref, box: box, rotation: page.rotation, scale: scale, in: ctx)
        ctx.restoreGState()
    }

    /// The upright size of a PDFKit page in points.
    public static func displaySize(of page: PDFPage) -> CGSize {
        displaySize(box: page.bounds(for: .cropBox), rotation: page.rotation)
    }
}

/// Writes a PDF page by page with Core Graphics.
public final class PDFCanvas {
    public let context: CGContext
    private(set) public var pageCount = 0

    public init(url: URL, title: String? = nil) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        var info: [String: Any] = [kCGPDFContextCreator as String: "NexUtility"]
        if let title { info[kCGPDFContextTitle as String] = title }
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw DocsError.writeFailed(url.lastPathComponent)
        }
        context = ctx
    }

    static func beginPage(_ ctx: CGContext, size: CGSize) {
        var box = CGRect(origin: .zero, size: size)
        let boxData = NSData(bytes: &box, length: MemoryLayout<CGRect>.size)
        let info = [kCGPDFContextMediaBox as String: boxData] as CFDictionary
        ctx.beginPDFPage(info)
    }

    /// Adds one page of `size` points; `draw` gets the context with origin at the bottom-left.
    public func page(size: CGSize, _ draw: (CGContext) throws -> Void) rethrows {
        Self.beginPage(context, size: size)
        defer { context.endPDFPage(); pageCount += 1 }
        try autoreleasepool { try draw(context) }
    }

    public func close() { context.closePDF() }
}

/// Builds a new document from pages of other documents (merge, split, extract, workbench, rotate...).
/// Pages are copied, so sources stay untouched. Bookmarks are remapped to the new pages.
public final class PDFAssembler {
    public let output = PDFDocument()
    private let root = PDFOutline()
    private var hasOutline = false

    public init() {}

    public var pageCount: Int { output.pageCount }

    /// Copies `page` to the end, turned by `extraRotation` degrees clockwise. Returns its new index.
    @discardableResult
    public func append(_ page: PDFPage, extraRotation: Int = 0) -> Int {
        let copy = (page.copy() as? PDFPage) ?? page
        if extraRotation != 0 { copy.rotation = PageGeometry.normalized(page.rotation + extraRotation) }
        let index = output.pageCount
        output.insert(copy, at: index)
        return index
    }

    /// Copies pages (0-based indices; all when nil) of `doc`. Returns old index → new index.
    @discardableResult
    public func append(_ doc: PDFDocument, pages: [Int]? = nil, extraRotation: Int = 0) -> [Int: Int] {
        var map: [Int: Int] = [:]
        for i in pages ?? Array(0..<doc.pageCount) {
            guard let page = doc.page(at: i) else { continue }
            let newIndex = append(page, extraRotation: extraRotation)
            if map[i] == nil { map[i] = newIndex }
        }
        return map
    }

    /// Adds a top-level bookmark pointing at page `index` of the output. Returns it, to nest others under it.
    @discardableResult
    public func addBookmark(_ label: String, page index: Int, parent: PDFOutline? = nil) -> PDFOutline? {
        guard let page = output.page(at: index) else { return nil }
        let item = PDFOutline()
        item.label = label
        let size = page.bounds(for: .mediaBox)
        item.destination = PDFDestination(page: page, at: CGPoint(x: size.minX, y: size.maxY))
        let into = parent ?? root
        into.insertChild(item, at: into.numberOfChildren)
        hasOutline = true
        return item
    }

    /// Copies the bookmarks of `doc`, keeping only those whose page made it into the output.
    public func copyOutline(of doc: PDFDocument, pageMap: [Int: Int], under parent: PDFOutline? = nil) {
        guard let source = doc.outlineRoot else { return }
        copyChildren(of: source, doc: doc, pageMap: pageMap, into: parent ?? root)
    }

    private func copyChildren(of item: PDFOutline, doc: PDFDocument, pageMap: [Int: Int], into parent: PDFOutline) {
        for i in 0..<item.numberOfChildren {
            guard let child = item.child(at: i) else { continue }
            if let page = child.destination?.page, let newIndex = pageMap[doc.index(for: page)],
               let target = addBookmark(child.label ?? "Bookmark", page: newIndex, parent: parent) {
                target.isOpen = child.isOpen
                copyChildren(of: child, doc: doc, pageMap: pageMap, into: target)
            } else {
                copyChildren(of: child, doc: doc, pageMap: pageMap, into: parent)
            }
        }
    }

    /// Takes title, author, subject, keywords and creator from `doc`.
    public func copyAttributes(of doc: PDFDocument) {
        output.documentAttributes = doc.documentAttributes
    }

    /// The finished document (bookmarks attached).
    public func finish() -> PDFDocument {
        if hasOutline { output.outlineRoot = root }
        return output
    }
}

/// Password protection of a written PDF.
public struct PDFSecurity: Codable, Sendable, Equatable {
    /// Needed to open the file. Empty = opens without a password (restrictions only).
    public var openPassword: String = ""
    /// Needed to change restrictions. Empty = same as the open password.
    public var ownerPassword: String = ""
    public var allowPrinting = true
    public var allowCopying = true
    public var allowEditing = true
    public var allowComments = true
    public init() {}

    // Passwords are never encoded, so they don't end up in History, presets or sync.
    enum CodingKeys: String, CodingKey { case allowPrinting, allowCopying, allowEditing, allowComments }

    public var isActive: Bool { !openPassword.isEmpty || !ownerPassword.isEmpty }

    var permissionsMask: UInt {
        var mask: UInt = PDFAccessPermissions.allowsContentAccessibility.rawValue
        if allowPrinting { mask |= PDFAccessPermissions.allowsLowQualityPrinting.rawValue | PDFAccessPermissions.allowsHighQualityPrinting.rawValue }
        if allowCopying { mask |= PDFAccessPermissions.allowsContentCopying.rawValue }
        if allowEditing {
            mask |= PDFAccessPermissions.allowsDocumentChanges.rawValue | PDFAccessPermissions.allowsDocumentAssembly.rawValue
        }
        if allowComments { mask |= PDFAccessPermissions.allowsCommenting.rawValue | PDFAccessPermissions.allowsFormFieldEntry.rawValue }
        return mask
    }
}

/// How PDFKit writes a document.
public struct PDFSaveOptions: Sendable, Equatable {
    public var security: PDFSecurity?
    public var flattenAnnotations = false
    public var imagesAsJPEG = false
    public var optimizeImagesForScreen = false
    public init(security: PDFSecurity? = nil, flattenAnnotations: Bool = false, imagesAsJPEG: Bool = false,
                optimizeImagesForScreen: Bool = false) {
        self.security = security; self.flattenAnnotations = flattenAnnotations
        self.imagesAsJPEG = imagesAsJPEG; self.optimizeImagesForScreen = optimizeImagesForScreen
    }
}

public enum PDFWriter {
    public static func write(_ doc: PDFDocument, to url: URL, options: PDFSaveOptions = PDFSaveOptions()) throws {
        var opts: [PDFDocumentWriteOption: Any] = [:]
        if let s = options.security, s.isActive {
            let owner = s.ownerPassword.isEmpty ? s.openPassword : s.ownerPassword
            opts[.ownerPasswordOption] = owner
            if !s.openPassword.isEmpty { opts[.userPasswordOption] = s.openPassword }
            opts[.accessPermissionsOption] = NSNumber(value: s.permissionsMask)
        }
        if options.flattenAnnotations { opts[.burnInAnnotationsOption] = true }
        if options.imagesAsJPEG { opts[.saveImagesAsJPEGOption] = true }
        if options.optimizeImagesForScreen { opts[.optimizeImagesForScreenOption] = true }
        try? FileManager.default.removeItem(at: url)
        guard doc.write(to: url, withOptions: opts.isEmpty ? nil : opts) else {
            throw DocsError.writeFailed(url.lastPathComponent)
        }
    }

    /// Writes `doc` to `<workspace>/<name>` and returns the URL.
    public static func write(_ doc: PDFDocument, name: String, in workspace: URL,
                             options: PDFSaveOptions = PDFSaveOptions()) throws -> URL {
        let url = workspace.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(doc, to: url, options: options)
        return url
    }
}

/// Reads and writes the standard document fields.
public struct PDFMetadata: Codable, Sendable, Equatable {
    public var title = ""
    public var author = ""
    public var subject = ""
    public var keywords = ""
    public var creator = ""
    public init() {}

    public init(_ doc: PDFDocument) {
        let a = doc.documentAttributes ?? [:]
        title = a[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        author = a[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        subject = a[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
        creator = a[PDFDocumentAttribute.creatorAttribute] as? String ?? ""
        if let k = a[PDFDocumentAttribute.keywordsAttribute] as? [String] {
            keywords = k.joined(separator: ", ")
        } else if let k = a[PDFDocumentAttribute.keywordsAttribute] as? String {
            keywords = k
        }
    }

    public var keywordList: [String] {
        keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public func apply(to doc: PDFDocument, keepDates: Bool = true) {
        var a: [AnyHashable: Any] = keepDates ? (doc.documentAttributes ?? [:]) : [:]
        func set(_ key: PDFDocumentAttribute, _ value: Any?) {
            if let value { a[key] = value } else { a.removeValue(forKey: key) }
        }
        set(.titleAttribute, title.isEmpty ? nil : title)
        set(.authorAttribute, author.isEmpty ? nil : author)
        set(.subjectAttribute, subject.isEmpty ? nil : subject)
        set(.creatorAttribute, creator.isEmpty ? nil : creator)
        set(.keywordsAttribute, keywordList.isEmpty ? nil : keywordList)
        set(.modificationDateAttribute, Date())
        doc.documentAttributes = a
    }

    /// Removes every field, including dates and producer.
    public static func strip(_ doc: PDFDocument) {
        doc.documentAttributes = [:]
    }
}
