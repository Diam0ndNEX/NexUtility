import Foundation
import ImageIO
import NexCore

/// What happens to EXIF/GPS/IPTC data when a tool writes an image.
public enum MetadataPolicy: String, CaseIterable, Codable, Sendable, Identifiable {
    case keep, stripLocation, stripPrivate, stripAll
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .keep: "Keep all"
        case .stripLocation: "Remove location"
        case .stripPrivate: "Remove location and device"
        case .stripAll: "Remove everything"
        }
    }
    public var detail: String {
        switch self {
        case .keep: "Metadata is copied unchanged."
        case .stripLocation: "GPS position is removed, camera and dates stay."
        case .stripPrivate: "GPS, camera make, model, lens, serial numbers, owner and software are removed."
        case .stripAll: "All EXIF, GPS, IPTC and maker data is removed. Orientation and colour profile stay, so the photo looks the same."
        }
    }
}

/// Reading, filtering and rewriting image metadata.
public enum ImageMetadata {
    // Keys (as stored in property dictionaries) grouped by what they reveal.
    static let deviceTIFF: [CFString] = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware,
                                         kCGImagePropertyTIFFHostComputer, kCGImagePropertyTIFFArtist]
    static let deviceExif: [CFString] = [kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel,
                                         kCGImagePropertyExifLensSpecification, kCGImagePropertyExifBodySerialNumber,
                                         kCGImagePropertyExifLensSerialNumber, kCGImagePropertyExifCameraOwnerName]
    static let allTIFFPersonal: [CFString] = deviceTIFF + [kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFCopyright,
                                                           kCGImagePropertyTIFFImageDescription, kCGImagePropertyTIFFDocumentName]
    static let allExifPersonal: [CFString] = deviceExif + [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
                                                           kCGImagePropertyExifUserComment, kCGImagePropertyExifSubsecTimeOriginal,
                                                           kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifImageUniqueID]
    /// Dictionaries that only ever hold capture data (removed whole by "Remove everything").
    static let captureDictionaries: [CFString] = [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                                                  kCGImagePropertyMakerAppleDictionary, kCGImagePropertyExifAuxDictionary,
                                                  kCGImagePropertyMakerCanonDictionary, kCGImagePropertyMakerNikonDictionary,
                                                  kCGImagePropertyMakerFujiDictionary, kCGImagePropertyMakerOlympusDictionary,
                                                  kCGImagePropertyMakerPentaxDictionary, kCGImagePropertyMakerMinoltaDictionary,
                                                  kCGImagePropertyCIFFDictionary, kCGImagePropertyDNGDictionary]

    /// The metadata dictionaries worth carrying into a re-encoded image, filtered by `policy`.
    /// Size-related keys are dropped because the pixels may have been resized.
    public static func carried(_ props: [String: Any], policy: MetadataPolicy) -> [String: Any] {
        guard policy != .stripAll else { return [:] }
        var out: [String: Any] = [:]
        let keepDicts: [CFString] = [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
                                     kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary,
                                     kCGImagePropertyMakerAppleDictionary]
        for key in keepDicts {
            if let d = props[key as String] as? [String: Any] { out[key as String] = d }
        }
        if var exif = out[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension as String)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension as String)
            out[kCGImagePropertyExifDictionary as String] = exif
        }
        return apply(policy, to: out, removalValue: nil)
    }

    /// Removes what `policy` asks for. With `removalValue` set (kCFNull), removed keys are kept with that
    /// value, which tells CGImageDestinationAddImageFromSource to delete them.
    static func apply(_ policy: MetadataPolicy, to props: [String: Any], removalValue: Any?) -> [String: Any] {
        var out = props
        func remove(_ dict: CFString, keys: [CFString]) {
            guard var d = out[dict as String] as? [String: Any] else { return }
            for k in keys {
                if let rv = removalValue { d[k as String] = rv } else { d.removeValue(forKey: k as String) }
            }
            out[dict as String] = d
        }
        func removeDict(_ dict: CFString) {
            if let rv = removalValue { out[dict as String] = rv } else { out.removeValue(forKey: dict as String) }
        }
        switch policy {
        case .keep: break
        case .stripLocation:
            removeDict(kCGImagePropertyGPSDictionary)
        case .stripPrivate:
            removeDict(kCGImagePropertyGPSDictionary)
            removeDict(kCGImagePropertyExifAuxDictionary)
            remove(kCGImagePropertyTIFFDictionary, keys: deviceTIFF)
            remove(kCGImagePropertyExifDictionary, keys: deviceExif)
        case .stripAll:
            for d in captureDictionaries { removeDict(d) }
            remove(kCGImagePropertyTIFFDictionary, keys: allTIFFPersonal)
            remove(kCGImagePropertyExifDictionary, keys: allExifPersonal)
        }
        return out
    }

    /// Human-readable list of the private data still in `props` for a policy (empty = clean).
    public static func leftovers(_ props: [String: Any], policy: MetadataPolicy) -> [String] {
        var found: [String] = []
        let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        if policy != .keep {
            if gps[kCGImagePropertyGPSLatitude as String] != nil || gps[kCGImagePropertyGPSLongitude as String] != nil {
                found.append("GPS location")
            }
        }
        if policy == .stripPrivate || policy == .stripAll {
            for k in deviceTIFF where tiff[k as String] != nil { found.append("TIFF \(k)") }
            for k in deviceExif where exif[k as String] != nil { found.append("EXIF \(k)") }
        }
        if policy == .stripAll {
            for k in allExifPersonal where !deviceExif.contains(k) && exif[k as String] != nil { found.append("EXIF \(k)") }
            for k in allTIFFPersonal where !deviceTIFF.contains(k) && tiff[k as String] != nil { found.append("TIFF \(k)") }
            for d in [kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary, kCGImagePropertyExifAuxDictionary] {
                if let v = props[d as String] as? [String: Any], !v.isEmpty { found.append("\(d)") }
            }
        }
        return found
    }

    // MARK: Editing

    /// Changes the metadata tool can make. All optional; nil = leave as is.
    public struct Changes: Codable, Sendable, Equatable {
        public var policy: MetadataPolicy = .keep
        public var dateTaken: Date?
        /// Shift every capture date by this many seconds (wrong camera clock).
        public var shiftSeconds: Double?
        public var location: Coordinate?
        public var title: String?
        public var caption: String?
        public var keywords: [String]?
        public var copyright: String?
        public var author: String?
        public init() {}

        public var touchesFields: Bool {
            dateTaken != nil || shiftSeconds != nil || location != nil || title != nil || caption != nil
                || keywords != nil || copyright != nil || author != nil
        }
    }

    public struct Coordinate: Codable, Sendable, Equatable, Hashable {
        public var latitude: Double
        public var longitude: Double
        public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
        public var isValid: Bool { abs(latitude) <= 90 && abs(longitude) <= 180 }
    }

    /// EXIF dates are "yyyy:MM:dd HH:mm:ss" local time without zone; treat them as plain wall-clock values.
    static let exifDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    public static func exifString(_ date: Date, in zone: TimeZone = .current) -> String {
        // Wall-clock time in the user's zone, written without a zone like cameras do.
        let shifted = date.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: date)))
        return exifDateFormatter.string(from: shifted)
    }

    public static func shift(exif value: String, by seconds: Double) -> String? {
        guard let d = exifDateFormatter.date(from: value) else { return nil }
        return exifDateFormatter.string(from: d.addingTimeInterval(seconds))
    }

    /// Property dictionaries after `changes` (used by the re-encode path and to verify the lossless path).
    public static func edited(_ props: [String: Any], _ changes: Changes, removalValue: Any? = nil) -> [String: Any] {
        var out = apply(changes.policy, to: props, removalValue: removalValue)
        func set(_ dict: CFString, _ key: CFString, _ value: Any) {
            var d = out[dict as String] as? [String: Any] ?? [:]
            d[key as String] = value
            out[dict as String] = d
        }
        func get(_ dict: CFString, _ key: CFString) -> String? {
            (out[dict as String] as? [String: Any])?[key as String] as? String
        }
        if let date = changes.dateTaken {
            let s = exifString(date)
            set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, s)
            set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized, s)
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime, s)
        }
        if let secs = changes.shiftSeconds, secs != 0 {
            for (dict, key) in [(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal),
                                (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized),
                                (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime)] {
                if let v = get(dict, key), let s = shift(exif: v, by: secs) { set(dict, key, s) }
            }
        }
        if let loc = changes.location, loc.isValid {
            var gps = out[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
            gps[kCGImagePropertyGPSLatitude as String] = abs(loc.latitude)
            gps[kCGImagePropertyGPSLatitudeRef as String] = loc.latitude >= 0 ? "N" : "S"
            gps[kCGImagePropertyGPSLongitude as String] = abs(loc.longitude)
            gps[kCGImagePropertyGPSLongitudeRef as String] = loc.longitude >= 0 ? "E" : "W"
            out[kCGImagePropertyGPSDictionary as String] = gps
        }
        if let t = changes.title { set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName, t) }
        if let c = changes.caption {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCaptionAbstract, c)
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFImageDescription, c)
        }
        if let k = changes.keywords { set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCKeywords, k) }
        if let c = changes.copyright {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCopyrightNotice, c)
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFCopyright, c)
        }
        if let a = changes.author {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCByline, [a])
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFArtist, a)
        }
        return out
    }

    public enum WriteMethod: String, Sendable {
        /// Metadata changed, pixels untouched.
        case lossless
        /// The image had to be re-encoded (at maximum quality).
        case reencoded
    }

    /// Writes a copy of `src` with `changes` applied. Tries a lossless metadata rewrite first, checks the
    /// result by reading it back, and falls back to re-encoding when the format or a field resists.
    @discardableResult
    public static func write(_ src: URL, to dst: URL, changes: Changes) throws -> WriteMethod {
        let source = try ImageIOKit.source(src)
        guard let type = CGImageSourceGetType(source) else { throw JobFailure("Unknown image type.") }
        let original = ImageIOKit.properties(source)
        let expected = edited(original, changes)

        if try writeLossless(source, type: type, to: dst, changes: changes), verify(dst, expected: expected, changes: changes) {
            return .lossless
        }
        try? FileManager.default.removeItem(at: dst)
        if try writeFromSource(source, type: type, to: dst, changes: changes), verify(dst, expected: expected, changes: changes) {
            return .reencoded
        }
        try? FileManager.default.removeItem(at: dst)
        // Last resort: decode the pixels and write a fresh file with exactly the expected dictionaries.
        let image = try ImageIOKit.image(source)
        let format = ImageFormat(url: src) ?? .jpeg
        let outFormat = format.isWritable && format != .pdf && format != .gif ? format : .jpeg
        let data = try ImageIOKit.encode(image, as: outFormat,
                                         options: .init(quality: 1.0, metadata: carriedExact(expected)))
        try data.write(to: dst, options: .atomic)
        guard verify(dst, expected: expected, changes: changes) else {
            throw JobFailure("Could not write the metadata of \(src.lastPathComponent).")
        }
        return .reencoded
    }

    static func carriedExact(_ props: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
                    kCGImagePropertyIPTCDictionary] {
            if let d = props[key as String] as? [String: Any] { out[key as String] = d }
        }
        return out
    }

    /// CGImageDestinationCopyImageSource: rewrites metadata without touching the compressed pixels.
    static func writeLossless(_ source: CGImageSource, type: CFString, to dst: URL, changes: Changes) throws -> Bool {
        guard CGImageSourceGetCount(source) == 1 else { return false }
        guard let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let mutable = CGImageMetadataCreateMutableCopy(meta) else { return false }
        // Remove tags the policy doesn't allow.
        var removePaths: [CFString] = []
        let keepAll = ["tiff:Orientation", "tiff:XResolution", "tiff:YResolution", "tiff:ResolutionUnit",
                       "exif:ColorSpace", "exif:PixelXDimension", "exif:PixelYDimension"]
        let device = ["tiff:Make", "tiff:Model", "tiff:Software", "tiff:HostComputer", "tiff:Artist",
                      "exifEX:LensMake", "exifEX:LensModel", "exifEX:LensSpecification", "exifEX:BodySerialNumber",
                      "exifEX:LensSerialNumber", "exifEX:CameraOwnerName", "aux:SerialNumber", "aux:Lens", "aux:LensInfo",
                      "aux:LensSerialNumber", "aux:OwnerName"]
        CGImageMetadataEnumerateTagsUsingBlock(meta, nil, nil) { path, _ in
            let p = path as String
            let isGPS = p.hasPrefix("exif:GPS")
            switch changes.policy {
            case .keep: break
            case .stripLocation: if isGPS { removePaths.append(path) }
            case .stripPrivate: if isGPS || device.contains(p) || p.hasPrefix("aux:") { removePaths.append(path) }
            case .stripAll: if !keepAll.contains(p) { removePaths.append(path) }
            }
            return true
        }
        for p in removePaths { CGImageMetadataRemoveTagWithPath(mutable, nil, p) }

        func set(_ dict: CFString, _ key: CFString, _ value: CFTypeRef) {
            _ = CGImageMetadataSetValueMatchingImageProperty(mutable, dict, key, value)
        }
        let target = edited(ImageIOKit.properties(source), changes)
        func value(_ dict: CFString, _ key: CFString) -> Any? { (target[dict as String] as? [String: Any])?[key as String] }
        if changes.dateTaken != nil || (changes.shiftSeconds ?? 0) != 0 {
            for (d, k) in [(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal),
                           (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized),
                           (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime)] {
                if let v = value(d, k) as? String { set(d, k, v as CFString) }
            }
        }
        if let loc = changes.location, loc.isValid {
            let g = kCGImagePropertyGPSDictionary
            set(g, kCGImagePropertyGPSLatitude, NSNumber(value: abs(loc.latitude)))
            set(g, kCGImagePropertyGPSLatitudeRef, (loc.latitude >= 0 ? "N" : "S") as CFString)
            set(g, kCGImagePropertyGPSLongitude, NSNumber(value: abs(loc.longitude)))
            set(g, kCGImagePropertyGPSLongitudeRef, (loc.longitude >= 0 ? "E" : "W") as CFString)
        }
        let i = kCGImagePropertyIPTCDictionary, t = kCGImagePropertyTIFFDictionary
        if let v = changes.title { set(i, kCGImagePropertyIPTCObjectName, v as CFString) }
        if let v = changes.caption { set(i, kCGImagePropertyIPTCCaptionAbstract, v as CFString); set(t, kCGImagePropertyTIFFImageDescription, v as CFString) }
        if let v = changes.keywords { set(i, kCGImagePropertyIPTCKeywords, v as CFArray) }
        if let v = changes.copyright { set(i, kCGImagePropertyIPTCCopyrightNotice, v as CFString); set(t, kCGImagePropertyTIFFCopyright, v as CFString) }
        if let v = changes.author { set(i, kCGImagePropertyIPTCByline, [v] as CFArray); set(t, kCGImagePropertyTIFFArtist, v as CFString) }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type, 1, nil) else { return false }
        var opts: [CFString: Any] = [kCGImageDestinationMetadata: mutable, kCGImageDestinationMergeMetadata: false]
        if changes.policy != .keep && changes.location == nil { opts[kCGImageMetadataShouldExcludeGPS] = true }
        var err: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, source, opts as CFDictionary, &err) else { return false }
        try (data as Data).write(to: dst, options: .atomic)
        return true
    }

    /// CGImageDestinationAddImageFromSource with kCFNull removals (re-encodes lossy formats at quality 1).
    static func writeFromSource(_ source: CGImageSource, type: CFString, to dst: URL, changes: Changes) throws -> Bool {
        let count = CGImageSourceGetCount(source)
        guard let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, count, nil) else { return false }
        for index in 0..<count {
            var props = edited(ImageIOKit.properties(source, index: index), changes, removalValue: kCFNull as Any)
            props[kCGImageDestinationLossyCompressionQuality as String] = 1.0
            CGImageDestinationAddImageFromSource(dest, source, index, props as CFDictionary)
        }
        return CGImageDestinationFinalize(dest)
    }

    /// Reads the written file back and checks the policy and the edits took effect.
    static func verify(_ url: URL, expected: [String: Any], changes: Changes) -> Bool {
        let props = ImageIOKit.properties(url: url)
        guard !props.isEmpty else { return false }
        if !leftovers(props, policy: changes.policy).filter({ !(changes.location != nil && $0 == "GPS location") }).isEmpty {
            return false
        }
        func str(_ p: [String: Any], _ d: CFString, _ k: CFString) -> String? { (p[d as String] as? [String: Any])?[k as String] as? String }
        if changes.dateTaken != nil || (changes.shiftSeconds ?? 0) != 0 {
            let want = str(expected, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal)
            if let want, str(props, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal) != want { return false }
        }
        if let loc = changes.location, loc.isValid {
            guard let c = coordinate(props), abs(c.latitude - loc.latitude) < 0.0001, abs(c.longitude - loc.longitude) < 0.0001 else {
                return false
            }
        }
        if let t = changes.title, str(props, kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName) != t { return false }
        if let c = changes.copyright, str(props, kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCopyrightNotice) != c { return false }
        return true
    }

    /// GPS position from a property dictionary.
    public static func coordinate(_ props: [String: Any]) -> Coordinate? {
        guard let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              let lat = (gps[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue,
              let lon = (gps[kCGImagePropertyGPSLongitude as String] as? NSNumber)?.doubleValue else { return nil }
        let latRef = gps[kCGImagePropertyGPSLatitudeRef as String] as? String ?? "N"
        let lonRef = gps[kCGImagePropertyGPSLongitudeRef as String] as? String ?? "E"
        return Coordinate(latitude: latRef == "S" ? -lat : lat, longitude: lonRef == "W" ? -lon : lon)
    }
}
