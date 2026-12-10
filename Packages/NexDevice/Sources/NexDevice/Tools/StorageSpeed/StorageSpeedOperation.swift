import Foundation
import Darwin
import NexCore

public struct StorageSpeedResult: Codable, Sendable, Equatable {
    public var sequentialWrite: Double   // bytes/s
    public var sequentialRead: Double
    public var randomWrite: Double       // bytes/s with 4 KiB blocks
    public var randomRead: Double
    public var randomWriteIOPS: Double
    public var randomReadIOPS: Double
    public var fileSize: Int64
    public var date: Date
}

/// Measures storage speed with a temporary file that bypasses the cache (F_NOCACHE). The file is always
/// deleted, even when the test fails or is cancelled.
public struct StorageSpeedOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        /// Size of the sequential test file in MiB.
        public var sizeMiB: Int = 1024
        /// Seconds per random test.
        public var randomSeconds: Double = 3
        public init(sizeMiB: Int = 1024, randomSeconds: Double = 3) { self.sizeMiB = sizeMiB; self.randomSeconds = randomSeconds }
    }

    public var toolID: String { StorageSpeedTool.id }
    /// Folder for the temp file; the job workspace by default.
    public var folder: URL?
    public init(folder: URL? = nil) { self.folder = folder }

    static let chunk = 8 * 1024 * 1024
    static let block = 4096

    public func run(options: Options, context: JobContext) async throws -> StorageSpeedResult {
        let size = Int64(max(options.sizeMiB, 1)) * 1_048_576
        let dir = folder ?? context.workspace
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let free = StorageStats.snapshot()?.availableNow, free < size + 512 * 1_048_576 {
            throw JobFailure("Not enough free space: the test needs \(ByteCount.string(size + 512 * 1_048_576)) and \(ByteCount.string(free)) is free. Pick a smaller size.")
        }
        let url = dir.appendingPathComponent("nex-speedtest-\(UUID().uuidString).bin")
        defer { unlink(url.path) }

        // A buffer of random bytes so nothing along the way can compress it.
        var buffer = [UInt8](repeating: 0, count: Self.chunk)
        for i in stride(from: 0, to: buffer.count, by: 8) {
            var r = UInt64.random(in: .min ... .max)
            withUnsafeBytes(of: &r) { raw in for j in 0..<8 where i + j < buffer.count { buffer[i + j] = raw[j] } }
        }

        // 1. Sequential write
        context.report(0, "Sequential write")
        let fd = open(url.path, O_CREAT | O_RDWR | O_TRUNC, 0o600)
        guard fd >= 0 else { throw JobFailure("Couldn't create the test file (\(String(cString: strerror(errno)))).") }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var written: Int64 = 0
        let t0 = Date()
        while written < size {
            try context.checkCancellation()
            let n = Int(min(Int64(Self.chunk), size - written))
            let w = buffer.withUnsafeBytes { pwrite(fd, $0.baseAddress, n, off_t(written)) }
            guard w == n else { throw JobFailure("Write failed (\(String(cString: strerror(errno)))).") }
            written += Int64(w)
            context.report(0.3 * Double(written) / Double(size), "Sequential write")
        }
        fsync(fd)
        let seqWrite = Double(size) / max(Date().timeIntervalSince(t0), 1e-6)

        // 2. Sequential read
        var read: Int64 = 0
        let t1 = Date()
        try buffer.withUnsafeMutableBytes { raw in
            while read < size {
                try context.checkCancellation()
                let n = Int(min(Int64(Self.chunk), size - read))
                let r = pread(fd, raw.baseAddress, n, off_t(read))
                guard r > 0 else { throw JobFailure("Read failed (\(String(cString: strerror(errno)))).") }
                read += Int64(r)
                context.report(0.3 + 0.3 * Double(read) / Double(size), "Sequential read")
            }
        }
        let seqRead = Double(size) / max(Date().timeIntervalSince(t1), 1e-6)

        // 3. Random 4 KiB write, 4. random 4 KiB read
        let blocks = max(size / Int64(Self.block), 1)
        func random(write: Bool, start: Double) throws -> (bytesPerSecond: Double, iops: Double) {
            var ops = 0
            let begin = Date()
            var elapsed = 0.0
            try buffer.withUnsafeMutableBytes { raw in
                while elapsed < options.randomSeconds {
                    try context.checkCancellation()
                    for _ in 0..<64 {
                        let offset = off_t(Int64.random(in: 0..<blocks) * Int64(Self.block))
                        let r = write ? pwrite(fd, raw.baseAddress, Self.block, offset) : pread(fd, raw.baseAddress, Self.block, offset)
                        guard r == Self.block else { throw JobFailure("Random \(write ? "write" : "read") failed.") }
                        ops += 1
                    }
                    if write && ops % 1024 == 0 { fsync(fd) }
                    elapsed = Date().timeIntervalSince(begin)
                    context.report(start + 0.2 * min(elapsed / options.randomSeconds, 1), write ? "Random write" : "Random read")
                }
            }
            if write { fsync(fd) }
            let secs = max(Date().timeIntervalSince(begin), 1e-6)
            return (Double(ops * Self.block) / secs, Double(ops) / secs)
        }
        let rw = try random(write: true, start: 0.6)
        let rr = try random(write: false, start: 0.8)
        context.report(1, "Done")
        return StorageSpeedResult(sequentialWrite: seqWrite, sequentialRead: seqRead, randomWrite: rw.bytesPerSecond,
                                  randomRead: rr.bytesPerSecond, randomWriteIOPS: rw.iops, randomReadIOPS: rr.iops,
                                  fileSize: size, date: Date())
    }
}
