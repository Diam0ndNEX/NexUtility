import Foundation
import AVFoundation
import ImageIO
import NexCore

/// One labelled value in the metadata viewer.
public struct MetadataField: Identifiable, Hashable, Sendable {
    public var id: String { group + "." + key }
    public let group: String
    public let key: String
    public let value: String
}

public struct MetadataGroup: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public let title: String
    public let fields: [MetadataField]
}

/// Everything the viewer shows for one file.
public struct MetadataReport: Sendable {
    public var summary: [MetadataField] = []
    public var groups: [MetadataGroup] = []
    public var coordinate: ImageMetadata.Coordinate?
    /// Private data present (location, device...), as readable labels.
    public var privateItems: [String] = []
    public var isVideo = false
}

public enum MetadataReader {
    static func pretty(_ key: String) -> String {
        var k = key.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
        let known = ["Exif": "EXIF", "TIFF": "TIFF", "GPS": "GPS", "IPTC": "IPTC", "ExifAux": "EXIF Aux", "MakerApple": "Apple Maker Note",
                     "JFIF": "JFIF", "PNG": "PNG", "HEIF": "HEIF", "GIF": "GIF", "WebP": "WebP", "8BIM": "Photoshop"]
        if let n = known[k] { return n }
        // "DateTimeOriginal" → "Date Time Original"
        var out = ""
        for (i, ch) in k.enumerated() {
            if i > 0, ch.isUppercase, let prev = out.last, prev.isLowercase { out.append(" ") }
            out.append(ch)
        }
        k = out
        return k
    }

    static func describe(_ value: Any) -> String {
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            let d = n.doubleValue
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "Yes" : "No" }
            return d == d.rounded() && abs(d) < 1e12 ? String(Int64(d)) : String(format: "%.6g", d)
        case let a as [Any]: return a.map(describe).joined(separator: ", ")
        case let d as [String: Any]: return d.keys.sorted().map { "\(pretty($0)): \(describe(d[$0]!))" }.joined(separator: "; ")
        case let data as Data: return "\(data.count) bytes"
        default: return String(describing: value)
        }
    }

    public static func imageReport(_ props: [String: Any], url: URL) -> MetadataReport {
        var r = MetadataReport()
        func v(_ dict: CFString?, _ key: CFString) -> Any? {
            guard let dict else { return props[key as String] }
            return (props[dict as String] as? [String: Any])?[key as String]
        }
        let exif = kCGImagePropertyExifDictionary, tiff = kCGImagePropertyTIFFDictionary
        var s: [MetadataField] = []
        func add(_ k: String, _ value: Any?) { if let value { s.append(MetadataField(group: "Summary", key: k, value: describe(value))) } }
        add("File", url.lastPathComponent)
        add("File size", ByteFormat.string(MediaOutput.fileSize(url)))
        let size = ImageIOKit.orientedSize(url: url)
        if size.width > 0 {
            add("Dimensions", "\(Int(size.width)) × \(Int(size.height)) (\(String(format: "%.1f", size.width * size.height / 1_000_000)) MP)")
        }
        add("Format", (try? ImageIOKit.source(url)).flatMap { CGImageSourceGetType($0) as String? })
        add("Frames", ImageIOKit.frameCount(url: url) > 1 ? ImageIOKit.frameCount(url: url) : nil)
        add("Date taken", v(exif, kCGImagePropertyExifDateTimeOriginal))
        let make = v(tiff, kCGImagePropertyTIFFMake) as? String, model = v(tiff, kCGImagePropertyTIFFModel) as? String
        add("Camera", [make, model].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
        add("Lens", v(exif, kCGImagePropertyExifLensModel))
        var exposure: [String] = []
        if let t = (v(exif, kCGImagePropertyExifExposureTime) as? NSNumber)?.doubleValue, t > 0 {
            exposure.append(t < 1 ? "1/\(Int((1 / t).rounded())) s" : String(format: "%.1f s", t))
        }
        if let f = (v(exif, kCGImagePropertyExifFNumber) as? NSNumber)?.doubleValue { exposure.append(String(format: "ƒ/%.1f", f)) }
        if let iso = (v(exif, kCGImagePropertyExifISOSpeedRatings) as? [NSNumber])?.first { exposure.append("ISO \(iso.intValue)") }
        if let fl = (v(exif, kCGImagePropertyExifFocalLenIn35mmFilm) as? NSNumber)?.intValue { exposure.append("\(fl) mm (35 mm eq.)") }
        add("Exposure", exposure.isEmpty ? nil : exposure.joined(separator: " · "))
        add("Colour profile", v(nil, kCGImagePropertyProfileName))
        add("Depth", (v(nil, kCGImagePropertyDepth) as? NSNumber).map { "\($0.intValue) bits per channel" })
        add("Software", v(tiff, kCGImagePropertyTIFFSoftware))
        r.coordinate = ImageMetadata.coordinate(props)
        if let c = r.coordinate { add("Location", String(format: "%.5f, %.5f", c.latitude, c.longitude)) }
        r.summary = s
        r.privateItems = privacyLabels(props)
        // Every field, grouped by dictionary.
        var top: [MetadataField] = []
        var groups: [MetadataGroup] = []
        for key in props.keys.sorted() {
            if let d = props[key] as? [String: Any] {
                let title = pretty(key)
                let fields = d.keys.sorted().map { MetadataField(group: title, key: pretty($0), value: describe(d[$0]!)) }
                if !fields.isEmpty { groups.append(MetadataGroup(title: title, fields: fields)) }
            } else {
                top.append(MetadataField(group: "Image", key: pretty(key), value: describe(props[key]!)))
            }
        }
        r.groups = (top.isEmpty ? [] : [MetadataGroup(title: "Image", fields: top)]) + groups
        return r
    }

    /// What a stranger could learn from this file.
    public static func privacyLabels(_ props: [String: Any]) -> [String] {
        var out: [String] = []
        if ImageMetadata.coordinate(props) != nil { out.append("Exact location (GPS)") }
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        if tiff[kCGImagePropertyTIFFMake as String] != nil || tiff[kCGImagePropertyTIFFModel as String] != nil { out.append("Camera make and model") }
        if exif[kCGImagePropertyExifBodySerialNumber as String] != nil || exif[kCGImagePropertyExifLensSerialNumber as String] != nil {
            out.append("Serial numbers")
        }
        if exif[kCGImagePropertyExifCameraOwnerName as String] != nil || tiff[kCGImagePropertyTIFFArtist as String] != nil { out.append("Owner name") }
        if exif[kCGImagePropertyExifDateTimeOriginal as String] != nil { out.append("Date and time taken") }
        if tiff[kCGImagePropertyTIFFSoftware as String] != nil { out.append("Software version") }
        return out
    }

    /// Container, tracks and metadata of a video or audio file.
    public static func avReport(_ url: URL) async -> MetadataReport {
        var r = MetadataReport()
        r.isVideo = true
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        var s: [MetadataField] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { s.append(MetadataField(group: "Summary", key: k, value: v)) } }
        add("File", url.lastPathComponent)
        add("File size", ByteFormat.string(MediaOutput.fileSize(url)))
        if let d = try? await asset.load(.duration), d.seconds.isFinite {
            let t = Int(d.seconds.rounded())
            add("Duration", String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60))
        }
        var trackFields: [MetadataField] = []
        if let tracks = try? await asset.load(.tracks) {
            for (i, track) in tracks.enumerated() {
                let title = "Track \(i + 1) (\(track.mediaType.rawValue))"
                if let descs = try? await track.load(.formatDescriptions), let d = descs.first {
                    trackFields.append(MetadataField(group: "Tracks", key: title + " codec", value: fourCC(CMFormatDescriptionGetMediaSubType(d))))
                }
                if track.mediaType == .video {
                    if let size = try? await track.load(.naturalSize) {
                        trackFields.append(MetadataField(group: "Tracks", key: title + " size", value: "\(Int(size.width)) × \(Int(size.height))"))
                    }
                    if let fps = try? await track.load(.nominalFrameRate) {
                        trackFields.append(MetadataField(group: "Tracks", key: title + " frame rate", value: String(format: "%.2f fps", fps)))
                    }
                }
                if let rate = try? await track.load(.estimatedDataRate), rate > 0 {
                    trackFields.append(MetadataField(group: "Tracks", key: title + " bit rate", value: "\(Int(rate / 1000)) kbit/s"))
                }
            }
        }
        var metaFields: [MetadataField] = []
        if let items = try? await asset.load(.metadata) {
            for item in items {
                let key = item.commonKey?.rawValue ?? item.identifier?.rawValue ?? "?"
                var value = ""
                if let text = try? await item.load(.stringValue) {
                    value = text
                } else if let raw = try? await item.load(.value) {
                    value = describe(raw)
                }
                metaFields.append(MetadataField(group: "Metadata", key: key, value: value))
                if key.lowercased().contains("location"), let c = parseISO6709(value) { r.coordinate = c }
                if key.contains("make") || key.contains("model") { r.privateItems.append("Device: \(value)") }
            }
        }
        if let c = r.coordinate {
            add("Location", String(format: "%.5f, %.5f", c.latitude, c.longitude))
            r.privateItems.insert("Exact location (GPS)", at: 0)
        }
        r.summary = s
        r.groups = [MetadataGroup(title: "Tracks", fields: trackFields), MetadataGroup(title: "Metadata", fields: metaFields)].filter { !$0.fields.isEmpty }
        return r
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? String(code)
    }

    /// "+48.2082+016.3738+170.000/" → coordinate.
    static func parseISO6709(_ s: String) -> ImageMetadata.Coordinate? {
        let pattern = #"^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s),
              let lat = Double(s[a]), let lon = Double(s[b]) else { return nil }
        let c = ImageMetadata.Coordinate(latitude: lat, longitude: lon)
        return c.isValid ? c : nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Writes cleaned or edited copies of images (lossless when possible) and cleaned copies of videos.
public struct MetadataOperation: ToolOperation {
    public let urls: [URL]
    public let outputFolder: URL?
    public var toolID: String { MetadataTool.id }
    public init(urls: [URL], outputFolder: URL? = nil) { self.urls = urls; self.outputFolder = outputFolder }

    public func run(options: ImageMetadata.Changes, context: JobContext) async throws -> [ImageResult] {
        guard !urls.isEmpty else { throw JobFailure("Choose at least one file.") }
        guard options.policy != .keep || options.touchesFields else { throw JobFailure("Nothing to change: choose what to remove or edit.") }
        let folder = outputFolder ?? MediaOutput.folder("Cleaned")
        var results: [ImageResult] = []
        var skipped: [String] = []
        for (i, url) in urls.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(urls.count), url.lastPathComponent)
            let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
            var note: String?
            do {
                if ImageTypes.isImage(url) {
                    let method = try SecurityScoped.access(url) { try ImageMetadata.write(url, to: temp, changes: options) }
                    if method == .reencoded { note = "Re-encoded at maximum quality (this format can't be edited losslessly)." }
                } else {
                    guard options.policy != .keep else { skipped.append(url.lastPathComponent); continue }
                    try await Self.cleanVideo(url, to: temp)
                    if options.touchesFields { note = "Videos: metadata removed; date, location and text edits apply to photos only." }
                }
            } catch {
                skipped.append("\(url.lastPathComponent) (\(error.localizedDescription))")
                continue
            }
            let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: url.lastPathComponent) }
            let size = ImageIOKit.orientedSize(url: out)
            results.append(ImageResult(sourceName: url.lastPathComponent, output: out, inputBytes: MediaOutput.fileSize(url),
                                       outputBytes: MediaOutput.fileSize(out), width: Int(size.width), height: Int(size.height), note: note))
        }
        if results.isEmpty { throw JobFailure(skipped.isEmpty ? "Nothing was written." : "Could not process: " + skipped.joined(separator: ", ")) }
        if !skipped.isEmpty, var last = results.popLast() {
            last.note = [last.note, "Skipped: " + skipped.joined(separator: ", ")].compactMap { $0 }.joined(separator: " ")
            results.append(last)
        }
        return results
    }

    /// Passthrough export without metadata (no re-encode, so quality and size stay the same).
    static func cleanVideo(_ url: URL, to dst: URL) async throws {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw JobFailure("This file can't be rewritten.")
        }
        export.metadata = []
        export.metadataItemFilter = .forSharing()
        let ext = url.pathExtension.lowercased()
        let type: AVFileType = ext == "mp4" ? .mp4 : ext == "m4a" ? .m4a : ext == "m4v" ? .m4v : .mov
        try await export.export(to: dst, as: type)
    }
}
