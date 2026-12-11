import Foundation

/// Number formatting shared by the network tools.
public enum NetFormat {
    /// "12.3 ms", "0.42 ms", "1.24 s".
    public static func ms(_ value: Double?) -> String {
        guard let v = value, v.isFinite else { return "–" }
        if v >= 1000 { return String(format: "%.2f s", v / 1000) }
        if v >= 100 { return String(format: "%.0f ms", v) }
        if v >= 10 { return String(format: "%.1f ms", v) }
        return String(format: "%.2f ms", v)
    }

    /// Megabits per second from bits per second: "940 Mbps", "38.2 Mbps", "1.24 Gbps".
    public static func speed(_ bps: Double?) -> String {
        guard let b = bps, b.isFinite, b >= 0 else { return "–" }
        let mbps = b / 1_000_000
        if mbps >= 1000 { return String(format: "%.2f Gbps", mbps / 1000) }
        if mbps >= 100 { return String(format: "%.0f Mbps", mbps) }
        if mbps >= 10 { return String(format: "%.1f Mbps", mbps) }
        return String(format: "%.2f Mbps", mbps)
    }

    public static func mbps(_ bps: Double?) -> String {
        guard let b = bps, b.isFinite else { return "–" }
        let m = b / 1_000_000
        return m >= 100 ? String(format: "%.0f", m) : m >= 10 ? String(format: "%.1f", m) : String(format: "%.2f", m)
    }

    public static func percent(_ fraction: Double?, digits: Int = 1) -> String {
        guard let f = fraction, f.isFinite else { return "–" }
        return String(format: "%.\(digits)f %%", f * 100)
    }

    public static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// "2 h 05 min", "3 min 20 s", "12.4 s".
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "–" }
        if seconds < 0.001 { return "instant" }
        if seconds < 60 { return String(format: seconds < 10 ? "%.1f s" : "%.0f s", seconds) }
        let s = Int(seconds.rounded())
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60, sec = s % 60
        if d > 0 { return "\(d) d \(h) h" }
        if h > 0 { return String(format: "%d h %02d min", h, m) }
        return String(format: "%d min %02d s", m, sec)
    }

    public static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    public static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    /// Escapes one CSV field.
    public static func csv(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    public static func csvLine(_ fields: [String]) -> String { fields.map(csv).joined(separator: ",") }
}

/// Latency statistics for a run of probes. `nil` samples are lost packets.
public struct LatencyStats: Sendable, Equatable, Codable {
    public var sent: Int
    public var received: Int
    public var min: Double?
    public var avg: Double?
    public var max: Double?
    public var median: Double?
    public var stddev: Double?
    /// Mean absolute difference between consecutive replies (RFC 3550 style, unsmoothed).
    public var jitter: Double?

    public var lost: Int { sent - received }
    public var loss: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) }

    public init(samples: [Double?]) {
        sent = samples.count
        let ok = samples.compactMap { $0 }
        received = ok.count
        guard !ok.isEmpty else { return }
        min = ok.min(); max = ok.max()
        let mean = ok.reduce(0, +) / Double(ok.count)
        avg = mean
        let sorted = ok.sorted()
        median = sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        stddev = (ok.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(ok.count)).squareRoot()
        if ok.count >= 2 {
            var sum = 0.0
            for i in 1..<ok.count { sum += abs(ok[i] - ok[i - 1]) }
            jitter = sum / Double(ok.count - 1)
        } else {
            jitter = 0
        }
    }

    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let rank = Swift.max(0, Swift.min(Double(s.count - 1), p * Double(s.count - 1)))
        let lo = Int(rank.rounded(.down)), hi = Int(rank.rounded(.up))
        if lo == hi { return s[lo] }
        return s[lo] + (s[hi] - s[lo]) * (rank - Double(lo))
    }
}
