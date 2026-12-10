import Foundation
import AVFoundation

/// Song tags. Empty strings are left out.
public struct AudioTags: Codable, Sendable, Equatable {
    public var title = ""
    public var artist = ""
    public var album = ""
    public var albumArtist = ""
    public var genre = ""
    public var year = ""
    public var track = ""
    public var comment = ""
    /// JPEG or PNG bytes. Not stored in presets or History (see `CodingKeys`).
    public var artwork: Data?

    enum CodingKeys: String, CodingKey { case title, artist, album, albumArtist, genre, year, track, comment }
    public init() {}

    public var isEmpty: Bool {
        [title, artist, album, albumArtist, genre, year, track, comment].allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } && artwork == nil
    }

    /// Fills empty fields from `other`.
    public func filling(from other: AudioTags) -> AudioTags {
        var t = self
        if t.title.isEmpty { t.title = other.title }
        if t.artist.isEmpty { t.artist = other.artist }
        if t.album.isEmpty { t.album = other.album }
        if t.albumArtist.isEmpty { t.albumArtist = other.albumArtist }
        if t.genre.isEmpty { t.genre = other.genre }
        if t.year.isEmpty { t.year = other.year }
        if t.track.isEmpty { t.track = other.track }
        if t.comment.isEmpty { t.comment = other.comment }
        if t.artwork == nil { t.artwork = other.artwork }
        return t
    }
}

/// Reads and writes tags: MP4/M4A (iTunes atoms through AVFoundation), FLAC (Vorbis comments + picture) and
/// MP3 (ID3v2.3), all streamed or rewritten without re-encoding the sound.
public enum AudioTagIO {
    // MARK: Read

    public static func read(_ url: URL) async -> AudioTags {
        switch url.pathExtension.lowercased() {
        case "flac": return (try? FLACTags.read(url)) ?? AudioTags()
        case "mp3": return (try? ID3Tags.read(url)) ?? AudioTags()
        default: return await readAV(url)
        }
    }

    static func readAV(_ url: URL) async -> AudioTags {
        let asset = AVURLAsset(url: url)
        var t = AudioTags()
        guard let items = try? await asset.load(.metadata) else { return t }
        for item in items {
            let key = item.identifier ?? AVMetadataIdentifier(rawValue: "")
            if key == .commonIdentifierArtwork || key == .iTunesMetadataCoverArt || key == .id3MetadataAttachedPicture {
                if t.artwork == nil, let d = try? await item.load(.dataValue) { t.artwork = d }
                continue
            }
            guard let s = try? await item.load(.stringValue), !s.isEmpty else {
                if key == .iTunesMetadataTrackNumber, let d = try? await item.load(.dataValue), d.count >= 4 {
                    let n = Int(d[2]) << 8 | Int(d[3])
                    if n > 0 { t.track = String(n) }
                }
                continue
            }
            switch key {
            case .commonIdentifierTitle, .iTunesMetadataSongName: t.title = s
            case .commonIdentifierArtist, .iTunesMetadataArtist: t.artist = s
            case .commonIdentifierAlbumName, .iTunesMetadataAlbum: t.album = s
            case .iTunesMetadataAlbumArtist: t.albumArtist = s
            case .iTunesMetadataUserGenre, .commonIdentifierType: t.genre = s
            case .iTunesMetadataReleaseDate, .commonIdentifierCreationDate: t.year = String(s.prefix(4))
            case .iTunesMetadataUserComment, .commonIdentifierDescription: t.comment = s
            default: break
            }
        }
        return t
    }

    // MARK: Write

    /// MP4 metadata items for AVAssetWriter / export sessions.
    static func mp4Items(_ t: AudioTags) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: (NSCopying & NSObjectProtocol)?, dataType: String? = nil) -> AVMetadataItem? {
            guard let value else { return nil }
            if let s = value as? String, s.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value
            if let dataType { m.dataType = dataType }
            m.extendedLanguageTag = "und"
            return m
        }
        var items: [AVMetadataItem?] = [
            item(.iTunesMetadataSongName, t.title as NSString),
            item(.iTunesMetadataArtist, t.artist as NSString),
            item(.iTunesMetadataAlbum, t.album as NSString),
            item(.iTunesMetadataAlbumArtist, t.albumArtist as NSString),
            item(.iTunesMetadataUserGenre, t.genre as NSString),
            item(.iTunesMetadataReleaseDate, t.year as NSString),
            item(.iTunesMetadataUserComment, t.comment as NSString),
        ]
        if let n = Int(t.track.split(separator: "/").first ?? ""), n > 0, n < 65_536 {
            var bytes = [UInt8](repeating: 0, count: 8)
            bytes[2] = UInt8(n >> 8); bytes[3] = UInt8(n & 0xFF)
            items.append(item(.iTunesMetadataTrackNumber, Data(bytes) as NSData, dataType: kCMMetadataBaseDataType_RawData as String))
        }
        if let art = t.artwork {
            let png = art.starts(with: [0x89, 0x50, 0x4E, 0x47])
            items.append(item(.iTunesMetadataCoverArt, art as NSData,
                              dataType: (png ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String))
        }
        return items.compactMap { $0 }
    }

    /// Writes tags into a file and returns the new file (in `workspace`). The sound is copied, not re-encoded.
    static func write(_ tags: AudioTags, to source: URL, workspace: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let ext = source.pathExtension.lowercased()
        let out = workspace.appendingPathComponent(UUID().uuidString + "." + ext)
        switch ext {
        case "flac":
            try FLACTags.write(tags, from: source, to: out)
        case "mp3":
            try ID3Tags.write(tags, from: source, to: out)
        case "m4a", "m4r", "m4b", "mp4", "m4v", "mov", "aac":
            let tmp = workspace.appendingPathComponent(UUID().uuidString + (ext == "mov" ? ".mov" : ext == "mp4" || ext == "m4v" ? ".mp4" : ".m4a"))
            let type: AVFileType = ext == "mov" ? .mov : (ext == "mp4" || ext == "m4v") ? .mp4 : .m4a
            try await MediaExport.passthrough(AVURLAsset(url: source), to: tmp, fileType: type, metadata: mp4Items(tags), progress: progress)
            try FileManager.default.moveItem(at: tmp, to: out)
        default:
            throw MediaError("Tags can be written to M4A, M4R, MP4, FLAC and MP3 files. .\(ext) files keep their sound but get no tags.")
        }
        progress(1)
        return out
    }
}

// MARK: - FLAC

/// FLAC metadata blocks: keeps STREAMINFO and the audio frames, replaces VORBIS_COMMENT and PICTURE.
enum FLACTags {
    static func read(_ url: URL) throws -> AudioTags {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let (blocks, _) = try readBlocks(h)
        var t = AudioTags()
        for b in blocks {
            if b.type == 4 { apply(vorbis: b.data, to: &t) }
            if b.type == 6, t.artwork == nil { t.artwork = picture(b.data) }
        }
        return t
    }

    struct Block { var type: UInt8; var data: Data }

    /// Reads all metadata blocks; returns them and the offset where audio frames start.
    static func readBlocks(_ h: FileHandle) throws -> ([Block], UInt64) {
        try h.seek(toOffset: 0)
        var magic = try h.read(upToCount: 4) ?? Data()
        // Skip a leading ID3v2 tag some encoders add.
        if magic.starts(with: [0x49, 0x44, 0x33]) {
            let rest = try h.read(upToCount: 6) ?? Data()
            let header = magic + rest
            guard header.count == 10 else { throw MediaError("This FLAC file is damaged.") }
            let size = ID3Tags.syncsafe(header, at: 6)
            try h.seek(toOffset: UInt64(10 + size))
            magic = try h.read(upToCount: 4) ?? Data()
        }
        guard magic == Data("fLaC".utf8) else { throw MediaError("This isn't a FLAC file.") }
        var blocks: [Block] = []
        while true {
            guard let head = try h.read(upToCount: 4), head.count == 4 else { throw MediaError("This FLAC file is damaged.") }
            let last = head[0] & 0x80 != 0
            let type = head[0] & 0x7F
            let len = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            let data = len > 0 ? (try h.read(upToCount: len) ?? Data()) : Data()
            guard data.count == len else { throw MediaError("This FLAC file is damaged.") }
            blocks.append(Block(type: type, data: data))
            if last { break }
        }
        return (blocks, try h.offset())
    }

    static func apply(vorbis d: Data, to t: inout AudioTags) {
        var p = 0
        func u32() -> Int? {
            guard p + 4 <= d.count else { return nil }
            let v = Int(d[d.startIndex + p]) | Int(d[d.startIndex + p + 1]) << 8 | Int(d[d.startIndex + p + 2]) << 16 | Int(d[d.startIndex + p + 3]) << 24
            p += 4; return v
        }
        guard let vendorLen = u32() else { return }
        p += vendorLen
        guard let count = u32() else { return }
        for _ in 0..<count {
            guard let len = u32(), p + len <= d.count else { return }
            let s = String(decoding: d[(d.startIndex + p)..<(d.startIndex + p + len)], as: UTF8.self)
            p += len
            guard let eq = s.firstIndex(of: "=") else { continue }
            let key = s[..<eq].uppercased(), value = String(s[s.index(after: eq)...])
            switch key {
            case "TITLE": t.title = value
            case "ARTIST": t.artist = value
            case "ALBUM": t.album = value
            case "ALBUMARTIST": t.albumArtist = value
            case "GENRE": t.genre = value
            case "DATE", "YEAR": t.year = String(value.prefix(4))
            case "TRACKNUMBER": t.track = value
            case "COMMENT", "DESCRIPTION": t.comment = value
            default: break
            }
        }
    }

    static func picture(_ d: Data) -> Data? {
        var p = d.startIndex
        func u32() -> Int? {
            guard p + 4 <= d.endIndex else { return nil }
            let v = Int(d[p]) << 24 | Int(d[p + 1]) << 16 | Int(d[p + 2]) << 8 | Int(d[p + 3])
            p += 4; return v
        }
        guard u32() != nil, let mimeLen = u32() else { return nil }
        p += mimeLen
        guard let descLen = u32() else { return nil }
        p += descLen
        p += 16 // width, height, depth, colours
        guard let len = u32(), p + len <= d.endIndex else { return nil }
        return d[p..<(p + len)]
    }

    static func vorbisBlock(_ t: AudioTags) -> Data {
        var d = Data()
        func le32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        let vendor = Data("NexUtility".utf8)
        le32(vendor.count); d.append(vendor)
        let pairs: [(String, String)] = [("TITLE", t.title), ("ARTIST", t.artist), ("ALBUM", t.album), ("ALBUMARTIST", t.albumArtist),
                                         ("GENRE", t.genre), ("DATE", t.year), ("TRACKNUMBER", t.track), ("COMMENT", t.comment)]
            .filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }
        le32(pairs.count)
        for (k, v) in pairs { let e = Data("\(k)=\(v)".utf8); le32(e.count); d.append(e) }
        return d
    }

    static func pictureBlock(_ art: Data) -> Data {
        var d = Data()
        func be32(_ v: Int) { var x = UInt32(v).bigEndian; d.append(Data(bytes: &x, count: 4)) }
        let mime = Data((art.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg").utf8)
        be32(3) // front cover
        be32(mime.count); d.append(mime)
        be32(0)                       // description
        be32(0); be32(0); be32(0); be32(0)
        be32(art.count); d.append(art)
        return d
    }

    static func write(_ t: AudioTags, from src: URL, to dst: URL) throws {
        let h = try FileHandle(forReadingFrom: src)
        defer { try? h.close() }
        let (old, audioOffset) = try readBlocks(h)
        var blocks = old.filter { $0.type != 4 && $0.type != 6 && $0.type != 1 }   // drop comments, pictures, padding
        blocks.append(Block(type: 4, data: vorbisBlock(t)))
        if let art = t.artwork { blocks.append(Block(type: 6, data: pictureBlock(art))) }
        blocks.append(Block(type: 1, data: Data(count: 1024)))                        // padding for later edits
        // STREAMINFO must stay first.
        blocks.sort { ($0.type == 0 ? 0 : 1) < ($1.type == 0 ? 0 : 1) }
        var header = Data("fLaC".utf8)
        for (i, b) in blocks.enumerated() {
            guard b.data.count < 1 << 24 else { throw MediaError("The cover image is too big for FLAC (max 16 MB).") }
            header.append((i == blocks.count - 1 ? 0x80 : 0) | b.type)
            header.append(UInt8((b.data.count >> 16) & 0xFF)); header.append(UInt8((b.data.count >> 8) & 0xFF)); header.append(UInt8(b.data.count & 0xFF))
            header.append(b.data)
        }
        FileManager.default.createFile(atPath: dst.path, contents: header)
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        try out.seekToEnd()
        try h.seek(toOffset: audioOffset)
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
    }
}

// MARK: - MP3 (ID3v2.3)

enum ID3Tags {
    static func syncsafe(_ d: Data, at i: Int) -> Int {
        let s = d.startIndex + i
        return Int(d[s] & 0x7F) << 21 | Int(d[s + 1] & 0x7F) << 14 | Int(d[s + 2] & 0x7F) << 7 | Int(d[s + 3] & 0x7F)
    }

    /// Size of the ID3v2 tag at the start of the file (0 when none).
    static func tagSize(_ h: FileHandle) throws -> Int {
        try h.seek(toOffset: 0)
        guard let head = try h.read(upToCount: 10), head.count == 10, head.starts(with: [0x49, 0x44, 0x33]) else { return 0 }
        let footer = head[5] & 0x10 != 0
        return 10 + syncsafe(head, at: 6) + (footer ? 10 : 0)
    }

    static func read(_ url: URL) throws -> AudioTags {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = try tagSize(h)
        var t = AudioTags()
        guard size > 10 else { return t }
        try h.seek(toOffset: 0)
        guard let tag = try h.read(upToCount: size) else { return t }
        let version = tag[3]
        var p = 10
        if tag[5] & 0x40 != 0, p + 4 <= tag.count {   // extended header
            p += version == 4 ? syncsafe(tag, at: 10) : (Int(tag[10]) << 24 | Int(tag[11]) << 16 | Int(tag[12]) << 8 | Int(tag[13])) + 4
        }
        while p + 10 <= tag.count {
            let id = String(decoding: tag[p..<(p + 4)], as: UTF8.self)
            guard id.first?.isLetter == true || id.first?.isNumber == true else { break }
            let len = version == 4 ? syncsafe(tag, at: p + 4)
                : Int(tag[p + 4]) << 24 | Int(tag[p + 5]) << 16 | Int(tag[p + 6]) << 8 | Int(tag[p + 7])
            let start = p + 10
            guard len > 0, start + len <= tag.count else { break }
            let body = tag[start..<(start + len)]
            switch id {
            case "TIT2": t.title = text(body)
            case "TPE1": t.artist = text(body)
            case "TALB": t.album = text(body)
            case "TPE2": t.albumArtist = text(body)
            case "TCON": t.genre = genre(text(body))
            case "TYER", "TDRC": t.year = String(text(body).prefix(4))
            case "TRCK": t.track = text(body)
            case "COMM": t.comment = comment(body)
            case "APIC": if t.artwork == nil { t.artwork = apic(body) }
            default: break
            }
            p = start + len
        }
        return t
    }

    /// Decodes a text frame (encoding byte + text).
    static func text(_ body: Data) -> String {
        guard let enc = body.first else { return "" }
        let raw = body.dropFirst()
        let s: String?
        switch enc {
        case 1: s = String(data: raw, encoding: .utf16)
        case 2: s = String(data: raw, encoding: .utf16BigEndian)
        case 3: s = String(data: raw, encoding: .utf8)
        default: s = String(data: raw, encoding: .isoLatin1)
        }
        return (s ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\u{0}")).trimmingCharacters(in: .whitespaces)
    }

    /// "(17)Rock" / "(17)" → "Rock".
    static func genre(_ s: String) -> String {
        if s.hasPrefix("("), let close = s.firstIndex(of: ")") {
            let rest = s[s.index(after: close)...]
            if !rest.isEmpty { return String(rest) }
            let names = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
                         "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial"]
            if let n = Int(s[s.index(after: s.startIndex)..<close]), names.indices.contains(n) { return names[n] }
        }
        return s
    }

    static func comment(_ body: Data) -> String {
        guard body.count > 4 else { return "" }
        let enc = body[body.startIndex]
        let rest = body.dropFirst(4)   // encoding + language
        // Skip the short description (terminated by 0 or 00 00).
        let wide = enc == 1 || enc == 2
        var i = rest.startIndex
        while i < rest.endIndex {
            if wide { if i + 1 < rest.endIndex, rest[i] == 0, rest[i + 1] == 0 { i += 2; break }; i += 2 } else { if rest[i] == 0 { i += 1; break }; i += 1 }
        }
        var d = Data([enc]); d.append(rest[min(i, rest.endIndex)...])
        return text(d)
    }

    static func apic(_ body: Data) -> Data? {
        guard let enc = body.first else { return nil }
        var i = body.startIndex + 1
        while i < body.endIndex, body[i] != 0 { i += 1 }    // MIME
        i += 2                                               // 0 + picture type
        let wide = enc == 1 || enc == 2
        while i < body.endIndex {                            // description
            if wide { if i + 1 < body.endIndex, body[i] == 0, body[i + 1] == 0 { i += 2; break }; i += 2 } else { if body[i] == 0 { i += 1; break }; i += 1 }
        }
        return i < body.endIndex ? Data(body[i...]) : nil
    }

    static func frame(_ id: String, _ body: Data) -> Data {
        var d = Data(id.utf8)
        var len = UInt32(body.count).bigEndian
        d.append(Data(bytes: &len, count: 4))
        d.append(contentsOf: [0, 0])
        d.append(body)
        return d
    }

    static func textFrame(_ id: String, _ s: String) -> Data? {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var body = Data([1])                                   // UTF-16 with BOM (ID3v2.3 has no UTF-8)
        body.append(s.data(using: .utf16) ?? Data())           // Foundation adds the BOM
        return frame(id, body)
    }

    static func tagData(_ t: AudioTags) -> Data {
        var frames = Data()
        let texts: [(String, String)] = [("TIT2", t.title), ("TPE1", t.artist), ("TALB", t.album), ("TPE2", t.albumArtist),
                                         ("TCON", t.genre), ("TYER", t.year), ("TRCK", t.track)]
        for (id, s) in texts { if let f = textFrame(id, s) { frames.append(f) } }
        if !t.comment.isEmpty {
            var body = Data([1]); body.append(Data("eng".utf8))
            body.append(Data([0xFF, 0xFE, 0, 0]))              // empty description (BOM + terminator)
            body.append(t.comment.data(using: .utf16) ?? Data())
            frames.append(frame("COMM", body))
        }
        if let art = t.artwork {
            let png = art.starts(with: [0x89, 0x50, 0x4E, 0x47])
            var body = Data([0]); body.append(Data((png ? "image/png" : "image/jpeg").utf8)); body.append(contentsOf: [0, 3, 0])
            body.append(art)
            frames.append(frame("APIC", body))
        }
        frames.append(Data(count: 1024))                       // padding
        var head = Data([0x49, 0x44, 0x33, 3, 0, 0])
        let n = frames.count
        head.append(contentsOf: [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)])
        return head + frames
    }

    static func write(_ t: AudioTags, from src: URL, to dst: URL) throws {
        let h = try FileHandle(forReadingFrom: src)
        defer { try? h.close() }
        let old = try tagSize(h)
        FileManager.default.createFile(atPath: dst.path, contents: tagData(t))
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        try out.seekToEnd()
        try h.seek(toOffset: UInt64(old))
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
    }
}
