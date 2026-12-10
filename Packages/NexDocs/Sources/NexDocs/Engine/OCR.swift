import Foundation
import CoreGraphics
import CoreText
import Vision

/// Text recognition settings (Searchable PDF tool, Shortcuts).
public struct OCRSettings: Codable, Sendable, Equatable {
    public enum Accuracy: String, Codable, Sendable, CaseIterable, Identifiable {
        case accurate, fast
        public var id: String { rawValue }
        public var title: String { self == .accurate ? "Accurate" : "Fast" }
    }
    public var accuracy: Accuracy = .accurate
    /// Language identifiers ("en-US", "de-DE"...). Empty = detect automatically.
    public var languages: [String] = []
    public var languageCorrection = true
    public init() {}
}

/// One recognized line. `box` is normalized to the page image, origin bottom-left (Vision's space).
public struct OCRLine: Sendable, Equatable {
    public var text: String
    public var box: CGRect
    public var confidence: Float
}

public struct OCRPage: Sendable, Equatable {
    public var lines: [OCRLine]
    public var text: String { lines.map(\.text).joined(separator: "\n") }
    public var confidence: Float {
        guard !lines.isEmpty else { return 0 }
        return lines.map(\.confidence).reduce(0, +) / Float(lines.count)
    }
}

/// Structure of a page: Markdown text and tables (from RecognizeDocumentsRequest).
public struct OCRStructure: Sendable, Equatable {
    public var markdown: String
    public var tables: [[[String]]]
}

public enum OCREngine {
    /// Languages Vision can read, as identifiers ("en-US").
    public static func supportedLanguages() -> [String] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        var seen = Set<String>()
        return request.supportedRecognitionLanguages.map { $0.maximalIdentifier }.filter { seen.insert($0).inserted }
    }

    public static func displayName(_ id: String) -> String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }

    public static func recognize(_ image: CGImage, settings: OCRSettings) async throws -> OCRPage {
        var request = RecognizeTextRequest()
        request.recognitionLevel = settings.accuracy == .fast ? .fast : .accurate
        request.usesLanguageCorrection = settings.languageCorrection
        if settings.languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = settings.languages.map { Locale.Language(identifier: $0) }
        }
        let observations = try await request.perform(on: image, orientation: .up)
        let lines: [OCRLine] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return OCRLine(text: text, box: obs.boundingBox.cgRect, confidence: top.confidence)
        }
        return OCRPage(lines: sortedReadingOrder(lines))
    }

    /// Top to bottom, then left to right (lines on the same baseline stay together).
    static func sortedReadingOrder(_ lines: [OCRLine]) -> [OCRLine] {
        lines.sorted { a, b in
            let tolerance = min(a.box.height, b.box.height) * 0.5
            if abs(a.box.midY - b.box.midY) > tolerance { return a.box.midY > b.box.midY }
            return a.box.minX < b.box.minX
        }
    }

    /// Paragraphs, title and tables of a page as Markdown.
    public static func structure(_ image: CGImage) async throws -> OCRStructure {
        let request = RecognizeDocumentsRequest()
        let observations = try await request.perform(on: image, orientation: .up)
        guard let doc = observations.first?.document else { return OCRStructure(markdown: "", tables: []) }
        var md: [String] = []
        let title = doc.title?.transcript.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { md.append("# " + title) }
        for p in doc.paragraphs {
            let t = p.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || t == title { continue }
            md.append(t)
        }
        var tables: [[[String]]] = []
        for table in doc.tables {
            let rows: [[String]] = table.rows.map { row in
                row.map { $0.content.text.transcript.replacingOccurrences(of: "\n", with: " ") }
            }
            guard !rows.isEmpty else { continue }
            tables.append(rows)
            md.append(markdownTable(rows))
        }
        return OCRStructure(markdown: md.joined(separator: "\n\n"), tables: tables)
    }

    static func markdownTable(_ rows: [[String]]) -> String {
        let width = rows.map(\.count).max() ?? 0
        guard width > 0 else { return "" }
        func line(_ cells: [String]) -> String {
            let padded = cells + Array(repeating: "", count: width - cells.count)
            return "| " + padded.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        var out = [line(rows[0]), "|" + Array(repeating: " --- |", count: width).joined()]
        out += rows.dropFirst().map(line)
        return out.joined(separator: "\n")
    }

    /// CSV (RFC 4180) of a table.
    public static func csv(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { cell in
                cell.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" })
                    ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }
}

/// Draws recognized text invisibly over a page so it can be searched, selected and copied.
public enum TextLayer {
    /// `size` is the page size in points; boxes are normalized (origin bottom-left).
    public static func draw(_ lines: [OCRLine], pageSize size: CGSize, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines {
            let r = CGRect(x: line.box.minX * size.width, y: line.box.minY * size.height,
                           width: line.box.width * size.width, height: line.box.height * size.height)
            guard r.width > 1, r.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, max(r.height * 0.86, 2), nil)
            let attributed = NSAttributedString(string: line.text,
                                                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            let sx = width > 0 ? r.width / CGFloat(width) : 1
            ctx.textMatrix = CGAffineTransform(scaleX: sx, y: 1)
            ctx.textPosition = CGPoint(x: r.minX, y: r.minY + r.height * 0.18)
            CTLineDraw(ctLine, ctx)
        }
        ctx.restoreGState()
    }
}
