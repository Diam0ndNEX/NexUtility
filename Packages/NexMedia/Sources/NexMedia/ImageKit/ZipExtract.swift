import Foundation
import Compression
import NexCore

/// Minimal ZIP extractor (stored and deflate entries) for downloaded model packages.
/// Streams each entry to disk, so a 200 MB weight file never sits in memory.
enum ZipExtract {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    static func extract(_ zip: URL, to destination: URL) throws {
        let handle = try FileHandle(forReadingFrom: zip)
        defer { try? handle.close() }
        let entries = try centralDirectory(handle)
        let root = destination.standardizedFileURL
        for e in entries {
            // Refuse paths that would escape the destination.
            let target = destination.appendingPathComponent(e.name).standardizedFileURL
            guard target.path.hasPrefix(root.path), !e.name.contains("..") else { throw JobFailure("Unsafe path in archive: \(e.name)") }
            if e.name.hasSuffix("/") {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try handle.seek(toOffset: e.localHeaderOffset)
            guard let header = try handle.read(upToCount: 30), header.count == 30, header.zipU32(0) == 0x04034b50 else {
                throw JobFailure("Damaged archive.")
            }
            let dataStart = e.localHeaderOffset + 30 + UInt64(header.zipU16(26)) + UInt64(header.zipU16(28))
            try handle.seek(toOffset: dataStart)
            FileManager.default.createFile(atPath: target.path, contents: nil)
            let out = try FileHandle(forWritingTo: target)
            defer { try? out.close() }
            var remaining = e.compressedSize
            let chunk: UInt64 = 1 << 20
            switch e.method {
            case 0:
                while remaining > 0 {
                    let data = try autoreleasepool { try handle.read(upToCount: Int(min(chunk, remaining))) } ?? Data()
                    guard !data.isEmpty else { throw JobFailure("Archive ended early.") }
                    try out.write(contentsOf: data)
                    remaining -= UInt64(data.count)
                }
            case 8:
                let filter = try OutputFilter(.decompress, using: .zlib) { data in
                    if let data { try out.write(contentsOf: data) }
                }
                while remaining > 0 {
                    let data = try autoreleasepool { try handle.read(upToCount: Int(min(chunk, remaining))) } ?? Data()
                    guard !data.isEmpty else { throw JobFailure("Archive ended early.") }
                    try filter.write(data)
                    remaining -= UInt64(data.count)
                }
                try filter.finalize()
            default:
                throw JobFailure("Unsupported compression in archive (method \(e.method)).")
            }
        }
    }

    static func centralDirectory(_ handle: FileHandle) throws -> [Entry] {
        let size = try handle.seekToEnd()
        let tailLength = min(size, 65_557)
        try handle.seek(toOffset: size - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard tail.count >= 22 else { throw JobFailure("Not a zip archive.") }
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 { if tail.zipU32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { throw JobFailure("Not a zip archive.") }
        var count = UInt64(tail.zipU16(eocd + 10))
        var cdSize = UInt64(tail.zipU32(eocd + 12))
        var cdOffset = UInt64(tail.zipU32(eocd + 16))
        // ZIP64 end of central directory locator just before the EOCD.
        if (cdOffset == 0xFFFF_FFFF || count == 0xFFFF), eocd >= 20, tail.zipU32(eocd - 20) == 0x07064b50 {
            let z64Offset = tail.zipU64(eocd - 20 + 8)
            try handle.seek(toOffset: z64Offset)
            let z = try handle.read(upToCount: 56) ?? Data()
            guard z.count == 56, z.zipU32(0) == 0x06064b50 else { throw JobFailure("Damaged zip64 archive.") }
            count = z.zipU64(32); cdSize = z.zipU64(40); cdOffset = z.zipU64(48)
        }
        try handle.seek(toOffset: cdOffset)
        let cd = try handle.read(upToCount: Int(cdSize)) ?? Data()
        var entries: [Entry] = []
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.zipU32(p) == 0x02014b50 else { throw JobFailure("Damaged archive directory.") }
            let method = cd.zipU16(p + 10)
            var csize = UInt64(cd.zipU32(p + 20)), usize = UInt64(cd.zipU32(p + 24))
            let nameLen = Int(cd.zipU16(p + 28)), extraLen = Int(cd.zipU16(p + 30)), commentLen = Int(cd.zipU16(p + 32))
            var offset = UInt64(cd.zipU32(p + 42))
            let nameData = cd.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            // ZIP64 extra field (id 1) holds the real sizes and offset.
            var x = p + 46 + nameLen
            let extraEnd = x + extraLen
            while x + 4 <= extraEnd {
                let id = cd.zipU16(x), len = Int(cd.zipU16(x + 2))
                if id == 1 {
                    var q = x + 4
                    if usize == 0xFFFF_FFFF { usize = cd.zipU64(q); q += 8 }
                    if csize == 0xFFFF_FFFF { csize = cd.zipU64(q); q += 8 }
                    if offset == 0xFFFF_FFFF { offset = cd.zipU64(q); q += 8 }
                }
                x += 4 + len
            }
            entries.append(Entry(name: name, method: method, compressedSize: csize, uncompressedSize: usize, localHeaderOffset: offset))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }
}

fileprivate extension Data {
    func zipU16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func zipU32(_ i: Int) -> UInt32 { UInt32(zipU16(i)) | UInt32(zipU16(i + 2)) << 16 }
    func zipU64(_ i: Int) -> UInt64 { UInt64(zipU32(i)) | UInt64(zipU32(i + 4)) << 32 }
}
