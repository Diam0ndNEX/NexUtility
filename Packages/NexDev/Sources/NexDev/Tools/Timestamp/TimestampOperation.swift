import Foundation

public enum EpochUnit: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, seconds, milliseconds, microseconds, nanoseconds, excel, apple
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: "Detect"
        case .seconds: "Unix seconds"
        case .milliseconds: "Unix milliseconds"
        case .microseconds: "Unix microseconds"
        case .nanoseconds: "Unix nanoseconds"
        case .excel: "Excel serial date"
        case .apple: "Apple (since 2001)"
        }
    }
}

public struct ParsedTime: Sendable, Equatable {
    public let date: Date
    /// How the input was understood, e.g. "Unix milliseconds" or "ISO 8601".
    public let interpretation: String
}

public enum TimestampConverter {
    /// Days between 1899-12-30 (Excel's day 0 with the 1900 leap-year bug folded in) and 1970-01-01.
    static let excelEpochOffsetDays = 25569.0

    public static func parse(_ raw: String, unit: EpochUnit = .auto, zone: TimeZone = .current) -> ParsedTime? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.lowercased() == "now" { return ParsedTime(date: Date(), interpretation: "Now") }
        if let v = Double(s.replacingOccurrences(of: "_", with: "")), s.range(of: "^-?[0-9_]+(\\.[0-9]+)?$", options: .regularExpression) != nil {
            let u: EpochUnit
            if unit != .auto { u = unit }
            else {
                let a = abs(v)
                u = a < 1e11 ? .seconds : a < 1e14 ? .milliseconds : a < 1e17 ? .microseconds : .nanoseconds
            }
            let seconds: Double
            switch u {
            case .seconds, .auto: seconds = v
            case .milliseconds: seconds = v / 1e3
            case .microseconds: seconds = v / 1e6
            case .nanoseconds: seconds = v / 1e9
            case .excel: seconds = (v - excelEpochOffsetDays) * 86400
            case .apple: seconds = v + Date.timeIntervalBetween1970AndReferenceDate
            }
            return ParsedTime(date: Date(timeIntervalSince1970: seconds), interpretation: u.title)
        }
        // ISO 8601 / RFC 3339, with or without fractional seconds and zone.
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime],
                                                    [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime, .withTimeZone]] {
            let f = ISO8601DateFormatter()
            f.formatOptions = opts
            if let d = f.date(from: s) { return ParsedTime(date: d, interpretation: "ISO 8601") }
        }
        let formats: [(String, String)] = [
            ("EEE, dd MMM yyyy HH:mm:ss Z", "RFC 2822"), ("EEE, d MMM yyyy HH:mm:ss Z", "RFC 2822"), ("dd MMM yyyy HH:mm:ss Z", "RFC 2822"),
            ("EEE, dd MMM yyyy HH:mm:ss zzz", "RFC 2822"), ("yyyy-MM-dd'T'HH:mm:ss.SSS", "ISO 8601 (local)"),
            ("yyyy-MM-dd'T'HH:mm:ss", "ISO 8601 (local)"), ("yyyy-MM-dd HH:mm:ss.SSS", "Date and time"), ("yyyy-MM-dd HH:mm:ss", "Date and time"),
            ("yyyy-MM-dd HH:mm", "Date and time"), ("yyyy-MM-dd", "Date"), ("dd.MM.yyyy HH:mm:ss", "Date and time"),
            ("dd.MM.yyyy HH:mm", "Date and time"), ("dd.MM.yyyy", "Date"), ("d.M.yyyy", "Date"), ("MM/dd/yyyy HH:mm:ss", "US date and time"),
            ("MM/dd/yyyy", "US date"), ("yyyy/MM/dd HH:mm:ss", "Date and time"), ("yyyy/MM/dd", "Date"),
            ("dd/MMM/yyyy:HH:mm:ss Z", "Log (Apache)"), ("EEE MMM d HH:mm:ss zzz yyyy", "Unix date"), ("EEE MMM d HH:mm:ss yyyy", "C asctime"),
            ("yyyyMMdd'T'HHmmss'Z'", "iCalendar UTC"), ("yyyyMMdd", "Compact date"),
        ]
        for (fmt, name) in formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = fmt.hasSuffix("'Z'") ? TimeZone(identifier: "UTC") : zone
            f.dateFormat = fmt
            f.isLenient = false
            if let d = f.date(from: s) { return ParsedTime(date: d, interpretation: name) }
        }
        return nil
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: String { label }
        public let label: String
        public let value: String
    }

    public static func rows(for date: Date, zone: TimeZone, customFormat: String = "", now: Date = Date()) -> [Row] {
        let t = date.timeIntervalSince1970
        func intString(_ v: Double) -> String {
            guard v.isFinite, abs(v) < 9.2e18 else { return "out of range" }
            return String(Int64(v.rounded(.down)))
        }
        var rows: [Row] = [
            Row(label: "Unix seconds", value: t == t.rounded() ? intString(t) : String(format: "%.3f", t)),
            Row(label: "Unix milliseconds", value: intString((t * 1e3).rounded())),
            Row(label: "Unix microseconds", value: intString((t * 1e6).rounded())),
            Row(label: "Unix nanoseconds", value: intString((t * 1e9).rounded())),
        ]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(identifier: "UTC")
        rows.append(Row(label: "ISO 8601 (UTC)", value: iso.string(from: date)))
        iso.timeZone = zone
        rows.append(Row(label: "ISO 8601 (\(zone.identifier))", value: iso.string(from: date)))
        let rfc = DateFormatter()
        rfc.locale = Locale(identifier: "en_US_POSIX"); rfc.timeZone = zone
        rfc.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        rows.append(Row(label: "RFC 2822", value: rfc.string(from: date)))
        let human = DateFormatter()
        human.timeZone = zone; human.dateStyle = .full; human.timeStyle = .long
        rows.append(Row(label: "Readable", value: human.string(from: date)))
        if !customFormat.isEmpty {
            let c = DateFormatter()
            c.locale = Locale(identifier: "en_US_POSIX"); c.timeZone = zone; c.dateFormat = customFormat
            rows.append(Row(label: "Custom (\(customFormat))", value: c.string(from: date)))
        }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .full
        rows.append(Row(label: "Relative", value: rel.localizedString(for: date, relativeTo: now)))
        rows.append(Row(label: "Excel serial", value: String(format: "%.6f", t / 86400 + excelEpochOffsetDays)))
        rows.append(Row(label: "Apple reference (2001)", value: String(format: "%.0f", date.timeIntervalSinceReferenceDate)))
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = zone
        let comps = cal.dateComponents([.weekOfYear, .yearForWeekOfYear, .weekday], from: date)
        let dayOfYear = cal.ordinality(of: .day, in: .year, for: date) ?? 0
        rows.append(Row(label: "ISO week", value: "W\(String(format: "%02d", comps.weekOfYear ?? 0)) of \(comps.yearForWeekOfYear ?? 0)"))
        rows.append(Row(label: "Day of year", value: "\(dayOfYear)"))
        let offset = zone.secondsFromGMT(for: date)
        rows.append(Row(label: "UTC offset", value: offsetString(offset) + (zone.isDaylightSavingTime(for: date) ? " (summer time)" : "")))
        return rows
    }

    public static func offsetString(_ seconds: Int) -> String {
        let sign = seconds < 0 ? "-" : "+"
        let a = abs(seconds)
        return String(format: "UTC%@%02d:%02d", sign, a / 3600, (a % 3600) / 60)
    }

    /// One converted line per input line (CSV columns: first field is used).
    public static func batch(_ text: String, unit: EpochUnit, zone: TimeZone) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = zone
        return text.components(separatedBy: "\n").map { line in
            let field = line.split(separator: ",", maxSplits: 1).first.map(String.init) ?? line
            guard !field.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
            if let p = parse(field, unit: unit, zone: zone) { return "\(line),\(iso.string(from: p.date))" }
            return "\(line),"
        }.joined(separator: "\n")
    }
}
