import Foundation
#if canImport(os)
import os
#endif

/// Small logger: os.Logger on Apple platforms, plus an in-memory ring the Diagnostics page shows and exports.
public enum NexLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var ring: [String] = []
    private static let maxLines = 500

    public static func info(_ area: String, _ message: String) { write("INFO", area, message) }
    public static func error(_ area: String, _ message: String) { write("ERROR", area, message) }

    public static var recentLines: [String] {
        lock.lock(); defer { lock.unlock() }
        return ring
    }

    private static func write(_ level: String, _ area: String, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(level) [\(area)] \(message)"
        lock.lock()
        ring.append(line)
        if ring.count > maxLines { ring.removeFirst(ring.count - maxLines) }
        lock.unlock()
        #if canImport(os)
        let logger = Logger(subsystem: "com.nexutility.app", category: area)
        if level == "ERROR" { logger.error("\(message, privacy: .public)") } else { logger.info("\(message, privacy: .public)") }
        #endif
    }
}

public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
