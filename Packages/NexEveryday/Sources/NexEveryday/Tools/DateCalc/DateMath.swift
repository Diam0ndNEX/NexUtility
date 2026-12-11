import Foundation

public enum HolidayRegion: String, Codable, CaseIterable, Sendable, Identifiable {
    case none, austria, germany
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "Weekends only"
        case .austria: "Austria"
        case .germany: "Germany (nationwide)"
        }
    }
}

public struct Holiday: Hashable, Sendable {
    public let date: Date
    public let name: String
}

public enum DateMath {
    /// Gregorian calendar fixed to a time zone, so tests don't depend on the device.
    public static func calendar(_ tz: TimeZone = .current) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4   // ISO 8601 weeks
        return c
    }

    /// Easter Sunday (Anonymous Gregorian algorithm).
    public static func easter(_ year: Int, calendar: Calendar) -> Date {
        let a = year % 19, b = year / 100, c = year % 100, d = b / 4, e = b % 4
        let f = (b + 8) / 25, g = (b - f + 1) / 3, h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31, day = (h + l - 7 * m + 114) % 31 + 1
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    public static func holidays(_ year: Int, region: HolidayRegion, calendar: Calendar) -> [Holiday] {
        func d(_ m: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: m, day: day))! }
        let e = easter(year, calendar: calendar)
        func ed(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: e)! }
        switch region {
        case .none: return []
        case .austria:
            return [
                Holiday(date: d(1, 1), name: "New Year's Day"), Holiday(date: d(1, 6), name: "Epiphany"),
                Holiday(date: ed(1), name: "Easter Monday"), Holiday(date: d(5, 1), name: "Labour Day"),
                Holiday(date: ed(39), name: "Ascension Day"), Holiday(date: ed(50), name: "Whit Monday"),
                Holiday(date: ed(60), name: "Corpus Christi"), Holiday(date: d(8, 15), name: "Assumption Day"),
                Holiday(date: d(10, 26), name: "National Day"), Holiday(date: d(11, 1), name: "All Saints' Day"),
                Holiday(date: d(12, 8), name: "Immaculate Conception"), Holiday(date: d(12, 25), name: "Christmas Day"),
                Holiday(date: d(12, 26), name: "St. Stephen's Day"),
            ]
        case .germany:
            return [
                Holiday(date: d(1, 1), name: "New Year's Day"), Holiday(date: ed(-2), name: "Good Friday"),
                Holiday(date: ed(1), name: "Easter Monday"), Holiday(date: d(5, 1), name: "Labour Day"),
                Holiday(date: ed(39), name: "Ascension Day"), Holiday(date: ed(50), name: "Whit Monday"),
                Holiday(date: d(10, 3), name: "German Unity Day"), Holiday(date: d(12, 25), name: "Christmas Day"),
                Holiday(date: d(12, 26), name: "Second Christmas Day"),
            ]
        }
    }

    static func holidaySet(from: Date, to: Date, region: HolidayRegion, calendar: Calendar) -> Set<Date> {
        guard region != .none else { return [] }
        let y1 = calendar.component(.year, from: min(from, to)), y2 = calendar.component(.year, from: max(from, to))
        var s = Set<Date>()
        for y in y1...y2 { for h in holidays(y, region: region, calendar: calendar) { s.insert(calendar.startOfDay(for: h.date)) } }
        return s
    }

    public static func isWorkday(_ date: Date, holidays: Set<Date>, calendar: Calendar) -> Bool {
        !calendar.isDateInWeekend(date) && !holidays.contains(calendar.startOfDay(for: date))
    }

    /// Calendar difference as years, months and days.
    public static func difference(_ a: Date, _ b: Date, calendar: Calendar) -> DateComponents {
        calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b))
    }

    public static func days(_ a: Date, _ b: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
    }

    /// Workdays from a to b. Counts the end day; counts the start day when includeStart is set.
    public static func workdays(_ a: Date, _ b: Date, region: HolidayRegion, includeStart: Bool = false, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: min(a, b)), end = calendar.startOfDay(for: max(a, b))
        let hol = holidaySet(from: start, to: end, region: region, calendar: calendar)
        var count = 0
        var d = includeStart ? start : calendar.date(byAdding: .day, value: 1, to: start)!
        while d <= end {
            if isWorkday(d, holidays: hol, calendar: calendar) { count += 1 }
            d = calendar.date(byAdding: .day, value: 1, to: d)!
        }
        return a <= b ? count : -count
    }

    /// Adds working days, skipping weekends and holidays.
    public static func addWorkdays(_ n: Int, to date: Date, region: HolidayRegion, calendar: Calendar) -> Date {
        var d = calendar.startOfDay(for: date)
        let step = n >= 0 ? 1 : -1
        var left = abs(n)
        let far = calendar.date(byAdding: .day, value: step * (abs(n) * 2 + 30), to: d)!
        let hol = holidaySet(from: d, to: far, region: region, calendar: calendar)
        while left > 0 {
            d = calendar.date(byAdding: .day, value: step, to: d)!
            if isWorkday(d, holidays: hol, calendar: calendar) { left -= 1 }
        }
        return d
    }

    public struct Age: Equatable, Sendable {
        public let years: Int, months: Int, days: Int
        public let totalDays: Int
        public let nextBirthday: Date
        public let daysToBirthday: Int
        public let turning: Int
    }

    public static func age(born: Date, on today: Date, calendar: Calendar) -> Age {
        let b = calendar.startOfDay(for: born), t = calendar.startOfDay(for: today)
        let c = calendar.dateComponents([.year, .month, .day], from: b, to: t)
        let bc = calendar.dateComponents([.month, .day], from: b)
        var next = calendar.nextDate(after: calendar.date(byAdding: .day, value: -1, to: t)!, matching: bc,
                                     matchingPolicy: .nextTimePreservingSmallerComponents) ?? t
        next = calendar.startOfDay(for: next)
        let turning = calendar.component(.year, from: next) - calendar.component(.year, from: b)
        return Age(years: c.year ?? 0, months: c.month ?? 0, days: c.day ?? 0, totalDays: days(b, t, calendar: calendar),
                   nextBirthday: next, daysToBirthday: days(t, next, calendar: calendar), turning: turning)
    }

    public static func isoWeek(_ d: Date, calendar: Calendar) -> (week: Int, year: Int) {
        var c = Calendar(identifier: .iso8601)
        c.timeZone = calendar.timeZone
        return (c.component(.weekOfYear, from: d), c.component(.yearForWeekOfYear, from: d))
    }

    public static func dayOfYear(_ d: Date, calendar: Calendar) -> Int {
        calendar.ordinality(of: .day, in: .year, for: d) ?? 0
    }

    public static func isLeapYear(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }
}
