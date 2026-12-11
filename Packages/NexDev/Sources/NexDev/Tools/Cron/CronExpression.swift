import Foundation

/// A standard 5-field cron expression (minute hour day-of-month month day-of-week) plus @macros.
public struct CronExpression: Equatable, Sendable {
    public let minutes: Set<Int>
    public let hours: Set<Int>
    public let days: Set<Int>
    public let months: Set<Int>
    public let weekdays: Set<Int>      // 0 = Sunday
    let dayRestricted: Bool
    let weekdayRestricted: Bool
    public let fields: [String]
    public let reboot: Bool

    static let monthNames = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
    static let dayNames = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]

    public init(_ text: String) throws {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let macros = ["@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *", "@weekly": "0 0 * * 0",
                      "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@hourly": "0 * * * *"]
        reboot = t.lowercased() == "@reboot"
        if reboot { t = "* * * * *" }
        if let m = macros[t.lowercased()] { t = m }
        let f = t.split(whereSeparator: \.isWhitespace).map(String.init)
        guard f.count == 5 else {
            throw CodecError(f.count == 6 ? "This has 6 fields. Standard cron has 5 (minute hour day month weekday); remove the seconds or year field."
                                          : "A cron expression has 5 fields: minute hour day-of-month month day-of-week.")
        }
        fields = f
        minutes = try Self.parse(f[0], 0...59, "minute")
        hours = try Self.parse(f[1], 0...23, "hour")
        days = try Self.parse(f[2], 1...31, "day of month")
        months = try Self.parse(f[3], 1...12, "month", names: Self.monthNames, nameOffset: 1)
        var wd = try Self.parse(f[4], 0...7, "day of week", names: Self.dayNames, nameOffset: 0)
        if wd.contains(7) { wd.remove(7); wd.insert(0) }
        weekdays = wd
        dayRestricted = f[2] != "*" && f[2] != "?"
        weekdayRestricted = f[4] != "*" && f[4] != "?"
    }

    static func parse(_ field: String, _ range: ClosedRange<Int>, _ name: String, names: [String] = [], nameOffset: Int = 0) throws -> Set<Int> {
        var out = Set<Int>()
        func value(_ s: String) throws -> Int {
            if let v = Int(s) { return v }
            if let i = names.firstIndex(of: s.uppercased()) { return i + nameOffset }
            throw CodecError("“\(s)” isn't valid in the \(name) field.")
        }
        for part in field.split(separator: ",") {
            var p = String(part)
            var step = 1
            if let slash = p.firstIndex(of: "/") {
                guard let s = Int(p[p.index(after: slash)...]), s > 0 else { throw CodecError("The step in “\(part)” must be a positive number.") }
                step = s
                p = String(p[..<slash])
            }
            var lo = range.lowerBound, hi = range.upperBound
            if p == "*" || p == "?" {
            } else if let dash = p.firstIndex(of: "-") {
                lo = try value(String(p[..<dash])); hi = try value(String(p[p.index(after: dash)...]))
            } else {
                lo = try value(p)
                hi = step > 1 ? range.upperBound : lo
            }
            guard range.contains(lo), range.contains(hi), lo <= hi else {
                throw CodecError("“\(part)” is outside \(range.lowerBound)–\(range.upperBound) for the \(name) field.")
            }
            for v in stride(from: lo, through: hi, by: step) { out.insert(v) }
        }
        return out
    }

    public func matches(_ date: Date, calendar: Calendar) -> Bool {
        let c = calendar.dateComponents([.minute, .hour, .day, .month, .weekday], from: date)
        guard let mi = c.minute, let h = c.hour, let d = c.day, let mo = c.month, let wd = c.weekday else { return false }
        guard minutes.contains(mi), hours.contains(h), months.contains(mo) else { return false }
        let dayOK = days.contains(d), wdOK = weekdays.contains(wd - 1)
        if dayRestricted && weekdayRestricted { return dayOK || wdOK }
        return dayOK && wdOK
    }

    /// The next `count` run times after `from`, searching up to 5 years ahead.
    public func nextRuns(after from: Date, count: Int = 5, calendar: Calendar = .current) -> [Date] {
        guard !reboot else { return [] }
        var out: [Date] = []
        var cal = calendar
        cal.locale = Locale(identifier: "en_US_POSIX")
        guard var d = cal.date(bySetting: .second, value: 0, of: from.addingTimeInterval(60)) else { return [] }
        if d <= from { d = d.addingTimeInterval(60) }
        let limit = from.addingTimeInterval(5 * 366 * 86400)
        while out.count < count && d < limit {
            let c = cal.dateComponents([.minute, .hour, .month], from: d)
            if let mo = c.month, !months.contains(mo) {
                d = cal.nextDate(after: d, matching: DateComponents(day: 1, hour: 0, minute: 0), matchingPolicy: .nextTime) ?? limit
                continue
            }
            if !dayMatches(d, cal) {
                d = cal.nextDate(after: d, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? limit
                continue
            }
            if let h = c.hour, !hours.contains(h) {
                d = cal.nextDate(after: d, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? limit
                continue
            }
            if matches(d, calendar: cal) { out.append(d) }
            d = d.addingTimeInterval(60)
        }
        return out
    }

    func dayMatches(_ d: Date, _ cal: Calendar) -> Bool {
        let c = cal.dateComponents([.day, .weekday], from: d)
        let dayOK = days.contains(c.day ?? 0), wdOK = weekdays.contains((c.weekday ?? 1) - 1)
        if dayRestricted && weekdayRestricted { return dayOK || wdOK }
        return dayOK && wdOK
    }

    // MARK: Plain English

    public var explanation: String {
        if reboot { return "Once, when the system starts." }
        var parts: [String] = []
        let f = fields
        // Time
        if f[0] == "*" && f[1] == "*" { parts.append("Every minute") }
        else if f[0].hasPrefix("*/") && f[1] == "*" { parts.append("Every \(f[0].dropFirst(2)) minutes") }
        else if minutes.count == 1 && hours.count == 1 { parts.append("At \(String(format: "%02d:%02d", hours.first!, minutes.first!))") }
        else if minutes.count == 1 && f[1] == "*" { parts.append("At minute \(minutes.first!) of every hour") }
        else if minutes.count == 1 && hours.count > 1 {
            let times = hours.sorted().prefix(8).map { String(format: "%02d:%02d", $0, minutes.first!) }
            parts.append("At \(list(times))\(hours.count > 8 ? " and more" : "")")
        } else {
            parts.append(describe(f[0], minutes, unit: "minute", all: 0...59))
            parts.append(describe(f[1], hours, unit: "hour", all: 0...23))
        }
        if dayRestricted { parts.append("on day \(rangeText(f[2], days)) of the month") }
        if weekdayRestricted {
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            let w = weekdays.sorted()
            let text: String
            if w == [1, 2, 3, 4, 5] { text = "Monday to Friday" }
            else if w == [0, 6] { text = "Saturday and Sunday" }
            else { text = list(w.map { names[$0] }) }
            parts.append((dayRestricted ? "or on " : "on ") + text)
        }
        if f[3] != "*" {
            let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
            parts.append("in " + list(months.sorted().map { names[$0 - 1] }))
        }
        return parts.joined(separator: ", ") + "."
    }

    func describe(_ field: String, _ values: Set<Int>, unit: String, all: ClosedRange<Int>) -> String {
        if field == "*" { return "every \(unit)" }
        if field.hasPrefix("*/") { return "every \(field.dropFirst(2)) \(unit)s" }
        return "\(unit) \(rangeText(field, values))"
    }

    func rangeText(_ field: String, _ values: Set<Int>) -> String {
        if field.contains("-") && !field.contains(",") && !field.contains("/") { return field.replacingOccurrences(of: "-", with: " to ") }
        return list(values.sorted().prefix(12).map(String.init)) + (values.count > 12 ? " …" : "")
    }

    func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}

// MARK: - chmod

public struct FileMode: Equatable, Sendable {
    /// Permission bits, e.g. 0o755 (plus setuid 0o4000, setgid 0o2000, sticky 0o1000).
    public var bits: Int

    public init(bits: Int) { self.bits = bits & 0o7777 }

    public init?(octal: String) {
        let t = octal.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(t.count), let v = Int(t, radix: 8) else { return nil }
        self.init(bits: v)
    }

    /// Accepts "rwxr-xr-x" or "-rwxr-xr-x" (ls -l style), with s/S/t/T.
    public init?(symbolic: String) {
        var s = symbolic.trimmingCharacters(in: .whitespaces)
        if s.count == 10 { s.removeFirst() }
        guard s.count == 9 else { return nil }
        let c = Array(s)
        var b = 0
        let shifts = [6, 3, 0]
        for g in 0..<3 {
            let r = c[g * 3], w = c[g * 3 + 1], x = c[g * 3 + 2]
            guard "r-".contains(r), "w-".contains(w), "xsStT-".contains(x) else { return nil }
            if r == "r" { b |= 4 << shifts[g] }
            if w == "w" { b |= 2 << shifts[g] }
            if "xst".contains(x) { b |= 1 << shifts[g] }
            if x == "s" || x == "S" { b |= g == 0 ? 0o4000 : (g == 1 ? 0o2000 : 0) }
            if x == "t" || x == "T" { b |= g == 2 ? 0o1000 : 0 }
        }
        self.init(bits: b)
    }

    public var octal: String { bits > 0o777 ? String(format: "%04o", bits) : String(format: "%03o", bits) }

    public var symbolic: String {
        var out = ""
        let shifts = [6, 3, 0]
        let special = [0o4000, 0o2000, 0o1000]
        for g in 0..<3 {
            let v = (bits >> shifts[g]) & 7
            out += v & 4 != 0 ? "r" : "-"
            out += v & 2 != 0 ? "w" : "-"
            let x = v & 1 != 0
            if bits & special[g] != 0 {
                out += g == 2 ? (x ? "t" : "T") : (x ? "s" : "S")
            } else { out += x ? "x" : "-" }
        }
        return out
    }

    public func has(_ who: Int, _ perm: Int) -> Bool { bits & (perm << ((2 - who) * 3)) != 0 }

    public mutating func toggle(_ who: Int, _ perm: Int) { bits ^= perm << ((2 - who) * 3) }
}
