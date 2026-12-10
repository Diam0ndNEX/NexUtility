import Foundation

/// Writes a zip archive (stored, no compression) as a stream, one file at a time, with data descriptors
/// and Zip64 for big files, so folders of any size download without temp files.
public struct ZipStreamWriter {
    struct Entry { let name: [UInt8]; let offset: UInt64; let crc: UInt32; let size: UInt64; let dosTime: UInt16; let dosDate: UInt16; let isDir: Bool }
    private var entries: [Entry] = []
    private(set) var offset: UInt64 = 0
    public init() {}

    static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
    static func le64(_ v: UInt64) -> [UInt8] { le32(UInt32(v & 0xFFFFFFFF)) + le32(UInt32(v >> 32)) }

    static func dos(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let y = max(1980, c.year ?? 1980)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16((y - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    /// Local header for the next file. Write it, then the file bytes, then `finishFile`.
    public mutating func localHeader(name: String, modified: Date, isDirectory: Bool = false) -> Data {
        let n = Array((isDirectory && !name.hasSuffix("/") ? name + "/" : name).utf8)
        let (t, d) = Self.dos(modified)
        // Flags: bit 3 (data descriptor), bit 11 (UTF-8 names). Sizes come later; Zip64 extra reserves room.
        var h: [UInt8] = Self.le32(0x04034b50) + Self.le16(45) + Self.le16(isDirectory ? 0x0800 : 0x0808) + Self.le16(0) + Self.le16(t) + Self.le16(d)
        h += Self.le32(0) + Self.le32(isDirectory ? 0 : 0xFFFFFFFF) + Self.le32(isDirectory ? 0 : 0xFFFFFFFF)
        let extra: [UInt8] = isDirectory ? [] : Self.le16(0x0001) + Self.le16(16) + Self.le64(0) + Self.le64(0)
        h += Self.le16(UInt16(n.count)) + Self.le16(UInt16(extra.count)) + n + extra
        pending = (n, offset, t, d, isDirectory)
        offset += UInt64(h.count)
        if isDirectory {
            entries.append(Entry(name: n, offset: pending!.1, crc: 0, size: 0, dosTime: t, dosDate: d, isDir: true))
            pending = nil
        }
        return Data(h)
    }

    private var pending: ([UInt8], UInt64, UInt16, UInt16, Bool)?

    /// Data descriptor after the file's bytes (Zip64 form: 8-byte sizes).
    public mutating func finishFile(crc: UInt32, size: UInt64) -> Data {
        guard let p = pending else { return Data() }
        offset += size
        let dd: [UInt8] = Self.le32(0x08074b50) + Self.le32(crc) + Self.le64(size) + Self.le64(size)
        offset += UInt64(dd.count)
        entries.append(Entry(name: p.0, offset: p.1, crc: crc, size: size, dosTime: p.2, dosDate: p.3, isDir: false))
        pending = nil
        return Data(dd)
    }

    /// Central directory, Zip64 end records and the end-of-central-directory record.
    public mutating func finish() -> Data {
        var cd: [UInt8] = []
        let cdStart = offset
        for e in entries {
            let needs64 = e.size >= 0xFFFFFFFF || e.offset >= 0xFFFFFFFF || !e.isDir
            var extra: [UInt8] = []
            if needs64 && !e.isDir { extra = Self.le16(0x0001) + Self.le16(24) + Self.le64(e.size) + Self.le64(e.size) + Self.le64(e.offset) }
            cd += Self.le32(0x02014b50) + Self.le16(0x031E) + Self.le16(45) + Self.le16(e.isDir ? 0x0800 : 0x0808) + Self.le16(0)
            cd += Self.le16(e.dosTime) + Self.le16(e.dosDate) + Self.le32(e.crc)
            cd += Self.le32(e.isDir ? 0 : 0xFFFFFFFF) + Self.le32(e.isDir ? 0 : 0xFFFFFFFF)
            cd += Self.le16(UInt16(e.name.count)) + Self.le16(UInt16(extra.count)) + Self.le16(0) + Self.le16(0) + Self.le16(0)
            cd += Self.le32(e.isDir ? UInt32(0o40755) << 16 | 0x10 : UInt32(0o100644) << 16)
            cd += Self.le32(e.isDir ? UInt32(min(e.offset, 0xFFFFFFFF)) : 0xFFFFFFFF)
            cd += e.name + extra
        }
        let cdSize = UInt64(cd.count)
        let z64EndOffset = cdStart + cdSize
        var end: [UInt8] = []
        // Zip64 end of central directory record + locator.
        end += Self.le32(0x06064b50) + Self.le64(44) + Self.le16(0x031E) + Self.le16(45) + Self.le32(0) + Self.le32(0)
        end += Self.le64(UInt64(entries.count)) + Self.le64(UInt64(entries.count)) + Self.le64(cdSize) + Self.le64(cdStart)
        end += Self.le32(0x07064b50) + Self.le32(0) + Self.le64(z64EndOffset) + Self.le32(1)
        let count16 = UInt16(min(entries.count, 0xFFFF))
        end += Self.le32(0x06054b50) + Self.le16(0) + Self.le16(0) + Self.le16(count16) + Self.le16(count16)
        end += Self.le32(UInt32(min(cdSize, 0xFFFFFFFF))) + Self.le32(UInt32(min(cdStart, 0xFFFFFFFF))) + Self.le16(0)
        offset += UInt64(cd.count + end.count)
        return Data(cd + end)
    }
}
