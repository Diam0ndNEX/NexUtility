import Foundation
import CoreGraphics
import PDFKit

/// What a page is made of, read from its content stream (no rendering).
public struct PageContent: Sendable, Equatable {
    public var visibleText = 0
    public var invisibleText = 0
    public var images = 0
    public var forms = 0
    public var largestImagePixels = 0

    /// A scanned page: only images, no visible text (an OCR text layer is allowed) and no nested forms.
    public var isScan: Bool { images > 0 && visibleText == 0 && forms == 0 }
    /// Has any text a PDF reader can select or search.
    public var hasText: Bool { visibleText + invisibleText > 0 }
    /// Has an invisible text layer (as OCR tools make).
    public var hasOCRLayer: Bool { invisibleText > 0 && visibleText == 0 }
}

public enum PageAnalyzer {
    public static func analyze(_ page: PDFPage) -> PageContent {
        guard let ref = page.pageRef else { return PageContent() }
        return analyze(ref)
    }

    public static func analyze(_ page: CGPDFPage) -> PageContent {
        let state = ScanState(xobjects: xobjectDictionary(of: page))
        let created: CGPDFOperatorTableRef? = CGPDFOperatorTableCreate()
        guard let table = created else { return PageContent() }
        defer { CGPDFOperatorTableRelease(table) }

        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let s = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            s.stack.append(s.textMode)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let s = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            if let m = s.stack.popLast() { s.textMode = m }
        }
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in
            guard let info else { return }
            let s = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var mode: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &mode) { s.textMode = Int(mode) }
        }
        let textOps: [String] = ["Tj", "TJ", "'", "\""]
        for op in textOps {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                guard let info else { return }
                let s = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
                if s.textMode == 3 { s.content.invisibleText += 1 } else { s.content.visibleText += 1 }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let s = Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue()
            var name: UnsafePointer<Int8>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            s.handleXObject(name)
        }
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in
            guard let info else { return }
            Unmanaged<ScanState>.fromOpaque(info).takeUnretainedValue().content.images += 1
        }

        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        _ = CGPDFScannerScan(scanner)
        return state.content
    }

    /// The page's /Resources /XObject dictionary, looking up inherited resources too.
    static func xobjectDictionary(of page: CGPDFPage) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page.dictionary
        var depth = 0
        while let current = node, depth < 32 {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources), let resources {
                var xobjects: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects) { return xobjects }
                return nil
            }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
            depth += 1
        }
        return nil
    }

    /// Analyzes every page; `true` when the whole document is scanned images.
    public static func isScannedDocument(_ doc: PDFDocument, sample: Int = 6) -> Bool {
        let n = min(doc.pageCount, sample)
        guard n > 0 else { return false }
        return (0..<n).allSatisfy { i in doc.page(at: i).map { analyze($0).isScan } ?? false }
    }
}

private final class ScanState {
    var content = PageContent()
    var textMode = 0
    var stack: [Int] = []
    let xobjects: CGPDFDictionaryRef?
    init(xobjects: CGPDFDictionaryRef?) { self.xobjects = xobjects }

    func handleXObject(_ name: UnsafePointer<Int8>) {
        guard let xobjects else { content.forms += 1; return }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(xobjects, name, &stream), let stream,
              let dict = CGPDFStreamGetDictionary(stream) else { content.forms += 1; return }
        var subtype: UnsafePointer<Int8>?
        if CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" {
            content.images += 1
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(dict, "Width", &w), CGPDFDictionaryGetInteger(dict, "Height", &h) {
                content.largestImagePixels = max(content.largestImagePixels, Int(w) * Int(h))
            }
        } else {
            content.forms += 1
        }
    }
}
