import Foundation
import CoreGraphics
import CoreImage
import Vision
import NexCore

/// One area to redact. `rect` is normalised (0...1) with a top-left origin on the upright image.
public struct RedactionRegion: Identifiable, Codable, Sendable, Hashable {
    public static func == (a: RedactionRegion, b: RedactionRegion) -> Bool {
        a.id == b.id && a.kind == b.kind && a.enabled == b.enabled && a.text == b.text
            && a.rect.origin.x == b.rect.origin.x && a.rect.origin.y == b.rect.origin.y
            && a.rect.size.width == b.rect.size.width && a.rect.size.height == b.rect.size.height
    }
    public func hash(into h: inout Hasher) {
        h.combine(id); h.combine(enabled)
        h.combine(rect.origin.x); h.combine(rect.origin.y); h.combine(rect.size.width); h.combine(rect.size.height)
    }
    public var id = UUID()
    public var kind: RedactionKind
    public var rect: CGRect
    public var text: String?
    public var enabled = true
    public init(kind: RedactionKind, rect: CGRect, text: String? = nil, enabled: Bool = true) {
        self.kind = kind; self.rect = rect; self.text = text; self.enabled = enabled
    }
}

public enum RedactionStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case blur, pixelate, solid, blackBar
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .blur: "Blur"
        case .pixelate: "Pixelate"
        case .solid: "Solid colour"
        case .blackBar: "Black bar"
        }
    }
}

/// Finds faces, people, sensitive text and codes with Vision.
public enum RedactionDetector {
    public static func detect(_ image: CGImage, kinds: Set<RedactionKind>) throws -> [RedactionRegion] {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        var requests: [VNRequest] = []
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let barcodes = VNDetectBarcodesRequest()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        text.automaticallyDetectsLanguage = true
        text.minimumTextHeight = 0.008
        if kinds.contains(.face) { requests.append(faces) }
        if kinds.contains(.person) { requests.append(people) }
        if kinds.contains(.barcode) { requests.append(barcodes) }
        if kinds.contains(where: \.isText) { requests.append(text) }
        guard !requests.isEmpty else { return [] }
        try handler.perform(requests)

        var out: [RedactionRegion] = []
        // Vision rects are bottom-left based; flip to top-left.
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height) }
        func grow(_ r: CGRect, _ fx: Double, _ fy: Double) -> CGRect {
            r.insetBy(dx: -r.width * fx, dy: -r.height * fy).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        for f in faces.results ?? [] {
            // Faces: include hair and chin.
            var r = flip(f.boundingBox)
            r = CGRect(x: r.minX, y: r.minY - r.height * 0.25, width: r.width, height: r.height * 1.35)
            out.append(RedactionRegion(kind: .face, rect: grow(r, 0.12, 0.05)))
        }
        for p in people.results ?? [] { out.append(RedactionRegion(kind: .person, rect: flip(p.boundingBox))) }
        for b in barcodes.results ?? [] {
            out.append(RedactionRegion(kind: .barcode, rect: grow(flip(b.boundingBox), 0.08, 0.08), text: b.payloadStringValue))
        }
        let textKinds = kinds.filter(\.isText)
        for obs in text.results ?? [] {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let line = candidate.string
            for m in SensitiveText.find(in: line, kinds: Set(textKinds)) {
                let box = (try? candidate.boundingBox(for: m.range))?.boundingBox ?? obs.boundingBox
                out.append(RedactionRegion(kind: m.kind, rect: grow(flip(box), 0.02, 0.18), text: String(line[m.range])))
            }
        }
        return out.filter { $0.rect.width > 0 && $0.rect.height > 0 }
    }
}

/// Burns redactions into the pixels (nothing can be peeled off afterwards).
public enum RedactionRenderer {
    public struct Style: Codable, Sendable, Hashable {
        public var faces: RedactionStyle = .blur
        public var text: RedactionStyle = .solid
        public var color = "#111111"
        /// Extra margin around each box, in % of the image's shorter side.
        public var paddingPercent = 0.4
        public init() {}
    }

    public static func apply(_ image: CGImage, regions: [RedactionRegion], style: Style) throws -> CGImage {
        let active = regions.filter(\.enabled)
        guard !active.isEmpty else { return image }
        let W = Double(image.width), H = Double(image.height)
        let base = CIImage(cgImage: image)
        var output = base
        let pad = min(W, H) * style.paddingPercent / 100
        let fill = RGB(hex: style.color) ?? RGB(r: 0.07, g: 0.07, b: 0.07)
        for region in active {
            let r = region.rect
            // CI coordinates: bottom-left origin, pixels.
            let rect = CGRect(x: r.minX * W, y: (1 - r.maxY) * H, width: r.width * W, height: r.height * H)
                .insetBy(dx: -pad, dy: -pad).integral
                .intersection(base.extent)
            guard !rect.isEmpty else { continue }
            let s: RedactionStyle = [.face, .person].contains(region.kind) ? style.faces : style.text
            let patch: CIImage
            switch s {
            case .blur:
                // Strong enough that text and faces can't be read back; blur the already-redacted pixels.
                let sigma = max(8, min(rect.width, rect.height) * 0.35)
                patch = CIKit.blurred(output.cropped(to: rect), radius: sigma)
                    .composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: rect))
            case .pixelate:
                patch = CIKit.pixelated(output.cropped(to: rect), block: max(8, max(rect.width, rect.height) / 7))
            case .solid:
                patch = CIImage(color: CIColor(red: fill.r, green: fill.g, blue: fill.b)).cropped(to: rect)
            case .blackBar:
                patch = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: rect)
            }
            output = patch.composited(over: output)
        }
        return try CIKit.render(output.cropped(to: base.extent), space: ImageOps.workingSpace(for: image))
    }
}

/// Batch redaction: detect on every image (or use the boxes edited by hand), burn in, strip metadata.
public struct RedactOperation: ToolOperation {
    public struct Options: Codable, Sendable, Hashable {
        public var kinds: Set<RedactionKind> = [.face, .email, .phone, .card, .iban, .barcode, .address]
        public var style = RedactionRenderer.Style()
        public init() {}
    }

    public let items: [ImageItem]
    /// Boxes reviewed in the editor, by item. Items not listed are detected automatically.
    public let reviewed: [ImageItem: [RedactionRegion]]
    public let outputFolder: URL?
    public var toolID: String { RedactTool.id }

    public init(items: [ImageItem], reviewed: [ImageItem: [RedactionRegion]] = [:], outputFolder: URL? = nil) {
        self.items = items; self.reviewed = reviewed; self.outputFolder = outputFolder
    }

    public func run(options: Options, context: JobContext) async throws -> [ImageResult] {
        guard !items.isEmpty else { throw JobFailure("Choose at least one image.") }
        let folder = outputFolder ?? MediaOutput.folder("Redacted")
        var results: [ImageResult] = []
        // PDF pages are collected and written back as one image-only PDF (the text layer is gone).
        var pdfPages: [URL: [CGImage]] = [:]
        var total = 0
        for (i, item) in items.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(items.count), "Redacting \(item.displayName)")
            let image = try item.load(maxPixel: item.page != nil ? 2400 : nil)
            let regions = try reviewed[item] ?? RedactionDetector.detect(image, kinds: options.kinds)
            total += regions.filter(\.enabled).count
            let redacted = try RedactionRenderer.apply(image, regions: regions, style: options.style)
            if item.page != nil {
                pdfPages[item.url, default: []].append(redacted)
                continue
            }
            let format: ImageFormat = {
                if let f = ImageFormat(url: item.url), [.png, .jpeg, .heic].contains(f), f.isWritable { return f }
                return .png
            }()
            // No metadata at all: a redacted picture shouldn't leak the place it was taken.
            let data = try ImageIOKit.encode(redacted, as: format, options: .init(quality: 0.92))
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp)
            let out = try MediaOutput.withAccess(folder) {
                try context.commit(temp, to: folder, name: "\(item.displayName) redacted.\(format.fileExtension)")
            }
            results.append(ImageResult(sourceName: item.displayName, output: out, inputBytes: MediaOutput.fileSize(item.url),
                                       outputBytes: Int64(data.count), width: redacted.width, height: redacted.height,
                                       note: regions.contains(where: \.enabled) ? nil : "Nothing found to redact."))
        }
        for (url, pages) in pdfPages.sorted(by: { $0.key.path < $1.key.path }) {
            let data = try ImageIOKit.pdfData(pages, dpi: 200)
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp)
            let name = url.deletingPathExtension().lastPathComponent + " redacted.pdf"
            let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: name) }
            results.append(ImageResult(sourceName: url.lastPathComponent, output: out, inputBytes: MediaOutput.fileSize(url),
                                       outputBytes: Int64(data.count), width: pages[0].width, height: pages[0].height,
                                       note: "\(pages.count) page\(pages.count == 1 ? "" : "s"), flattened to images so hidden text can't be copied."))
        }
        context.report(1, "\(total) area\(total == 1 ? "" : "s") redacted")
        return results
    }
}
