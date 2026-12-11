import Foundation

/// Parses iOS Analytics exports (Settings › Privacy & Security › Analytics & Improvements › Analytics Data).
/// Formats change between iOS versions, so it looks for known keys anywhere in the text and tolerates
/// anything missing.
public struct BatteryHealthReport: Equatable, Sendable {
    public var cycleCount: Int?
    public var maximumCapacityPercent: Int?
    public var nominalChargeCapacity: Int?   // mAh
    public var rawMaxCapacity: Int?          // mAh
    public var maximumFCC: Int?              // mAh
    public var designCapacity: Int?          // mAh
    public var healthMetric: Int?
    public var averageTemperature: Int?
    public var sourceDate: Date?

    public var isEmpty: Bool { cycleCount == nil && maximumCapacityPercent == nil && nominalChargeCapacity == nil && rawMaxCapacity == nil }

    /// Capacity estimate from mAh values when the percent isn't in the file.
    public var estimatedHealth: Double? {
        if let p = maximumCapacityPercent { return Double(p) / 100 }
        guard let now = nominalChargeCapacity ?? rawMaxCapacity, let design = designCapacity ?? maximumFCC, design > 0 else { return nil }
        return min(Double(now) / Double(design), 1.2)
    }
}

public struct CrashReport: Equatable, Sendable, Identifiable {
    public var id: String { "\(name)|\(date?.timeIntervalSince1970 ?? 0)|\(file)" }
    public var name: String
    public var kind: String
    public var date: Date?
    public var osVersion: String?
    public var file: String
}

public enum AnalyticsLogParser {
    static let keyPattern = try! NSRegularExpression(pattern: #""(last_value_[A-Za-z]+)"\s*:\s*(-?\d+)"#)

    /// Battery values: the last occurrence of each key wins (files list oldest first).
    public static func battery(in text: String) -> BatteryHealthReport {
        var values: [String: Int] = [:]
        let ns = text as NSString
        keyPattern.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m, m.numberOfRanges == 3 else { return }
            values[ns.substring(with: m.range(at: 1))] = Int(ns.substring(with: m.range(at: 2)))
        }
        return BatteryHealthReport(
            cycleCount: values["last_value_CycleCount"],
            maximumCapacityPercent: values["last_value_MaximumCapacityPercent"],
            nominalChargeCapacity: values["last_value_NominalChargeCapacity"],
            rawMaxCapacity: values["last_value_AppleRawMaxCapacity"],
            maximumFCC: values["last_value_MaximumFCC"],
            designCapacity: values["last_value_DesignCapacity"],
            healthMetric: values["last_value_BatteryHealthMetric"],
            averageTemperature: values["last_value_AverageTemperature"],
            sourceDate: nil)
    }

    /// Merges reports from several files: newer non-nil values replace older ones.
    public static func merge(_ reports: [BatteryHealthReport]) -> BatteryHealthReport {
        let sorted = reports.sorted { ($0.sourceDate ?? .distantPast) < ($1.sourceDate ?? .distantPast) }
        var out = BatteryHealthReport()
        for r in sorted {
            out.cycleCount = r.cycleCount ?? out.cycleCount
            out.maximumCapacityPercent = r.maximumCapacityPercent ?? out.maximumCapacityPercent
            out.nominalChargeCapacity = r.nominalChargeCapacity ?? out.nominalChargeCapacity
            out.rawMaxCapacity = r.rawMaxCapacity ?? out.rawMaxCapacity
            out.maximumFCC = r.maximumFCC ?? out.maximumFCC
            out.designCapacity = r.designCapacity ?? out.designCapacity
            out.healthMetric = r.healthMetric ?? out.healthMetric
            out.averageTemperature = r.averageTemperature ?? out.averageTemperature
            out.sourceDate = r.sourceDate ?? out.sourceDate
        }
        return out
    }

    /// The JSON header on the first line of an .ips report.
    public static func crash(in text: String, fileName: String) -> CrashReport? {
        guard let firstLine = text.split(separator: "\n", maxSplits: 1).first,
              let data = firstLine.data(using: .utf8),
              let header = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              header["bug_type"] != nil else { return nil }
        let bug = "\(header["bug_type"] ?? "")"
        let name = (header["app_name"] as? String) ?? (header["name"] as? String) ?? (header["process_name"] as? String) ?? "Unknown"
        return CrashReport(name: name, kind: kind(bugType: bug), date: (header["timestamp"] as? String).flatMap(parseDate),
                           osVersion: header["os_version"] as? String, file: fileName)
    }

    public static func kind(bugType: String) -> String {
        switch bugType {
        case "109", "309": "App crash"
        case "210": "Kernel panic"
        case "288": "Hang or stackshot"
        case "298": "Memory pressure (Jetsam)"
        case "385": "Freeze (watchdog)"
        case "211": "Analytics"
        case "313", "202": "Diagnostics"
        default: "Report \(bugType)"
        }
    }

    /// "2026-12-01 09:41:02.00 +0100" and ISO 8601.
    static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return ISO8601DateFormatter().date(from: s)
    }

    /// Date in file names like "Analytics-2026-12-01-094102.ips.ca.synced".
    public static func dateFromFileName(_ name: String) -> Date? {
        guard let r = name.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.date(from: String(name[r]))
    }
}
