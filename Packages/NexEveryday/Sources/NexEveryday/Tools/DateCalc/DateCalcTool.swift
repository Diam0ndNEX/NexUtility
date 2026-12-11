import SwiftUI
import NexCore
import NexUI

/// Everyday › Date Calculator.
public enum DateCalcTool {
    public static let id = "everyday.date"
    public static let info = ToolInfo(
        id: id, title: "Date Calculator",
        subtitle: "Days between dates, working days with holidays, add or subtract days, age and next birthday, week numbers",
        symbol: "calendar.badge.clock", category: .everyday,
        keywords: ["date", "days between", "date difference", "business days", "working days", "workdays", "holidays",
                   "add days", "deadline", "age", "birthday", "countdown", "week number", "kw", "calendar week", "day of year",
                   "leap year", "weekday"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DateCalcView() } }
}

struct DateCalcView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case between = "Between", add = "Add", age = "Age", info = "Date info"
        var id: String { rawValue }
    }
    enum Unit: String, CaseIterable, Identifiable {
        case days = "Days", workdays = "Working days", weeks = "Weeks", months = "Months", years = "Years"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .between
    @State private var start = Date()
    @State private var end = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    @State private var includeEnd = false
    @AppStorage("everyday.date.region") private var region: HolidayRegion = .austria
    @State private var amount = 10
    @State private var unit: Unit = .days
    @State private var subtract = false
    @AppStorage("everyday.date.birthday") private var birthdayInterval: Double = 0
    @State private var showHolidays = false

    private let cal = DateMath.calendar()

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            switch mode {
            case .between:
                DatePicker("From", selection: $start, displayedComponents: .date)
                DatePicker("To", selection: $end, displayedComponents: .date)
                HStack {
                    Button("Today") { start = Date() }
                    Spacer()
                    Button { let t = start; start = end; end = t } label: { Label("Swap", systemImage: "arrow.up.arrow.down") }
                }
                .buttonStyle(.borderless)
            case .add:
                DatePicker("Start", selection: $start, displayedComponents: .date)
                Picker("Direction", selection: $subtract) { Text("Add").tag(false); Text("Subtract").tag(true) }
                    .pickerStyle(.segmented)
                Stepper(value: $amount, in: 0...100_000) {
                    HStack {
                        TextField("Amount", value: $amount, format: .number).keyboardType(.numberPad).frame(maxWidth: 90)
                        Text(unit.rawValue.lowercased()).foregroundStyle(.secondary)
                    }
                }
                Picker("Unit", selection: $unit) { ForEach(Unit.allCases) { Text($0.rawValue).tag($0) } }
            case .age:
                DatePicker("Born", selection: birthday, in: ...Date(), displayedComponents: .date)
            case .info:
                DatePicker("Date", selection: $start, displayedComponents: .date)
            }
        } options: {
            Picker("Holidays", selection: $region) { ForEach(HolidayRegion.allCases) { Text($0.title).tag($0) } }
            if mode == .between { Toggle("Count the end date too", isOn: $includeEnd) }
            Button { showHolidays.toggle() } label: {
                Label(showHolidays ? "Hide Holiday List" : "Show Holidays for \(String(cal.component(.year, from: start)))", systemImage: "list.bullet")
            }
            .disabled(region == .none)
            if showHolidays && region != .none {
                ForEach(DateMath.holidays(cal.component(.year, from: start), region: region, calendar: cal), id: \.self) { h in
                    ValueRow(h.name, h.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                }
            }
        } result: {
            switch mode {
            case .between: betweenResult
            case .add: addResult
            case .age: ageResult
            case .info: infoResult(start)
            }
        }
        .onAppear {
            if DemoMode.isActive {
                start = cal.date(from: DateComponents(year: 2026, month: 12, day: 10)) ?? Date()
                end = cal.date(from: DateComponents(year: 2027, month: 3, day: 31)) ?? Date()
            }
        }
    }

    private var birthday: Binding<Date> {
        Binding(get: { birthdayInterval == 0 ? (cal.date(byAdding: .year, value: -30, to: Date()) ?? Date()) : Date(timeIntervalSince1970: birthdayInterval) },
                set: { birthdayInterval = $0.timeIntervalSince1970 })
    }

    @ViewBuilder private var betweenResult: some View {
        let days = DateMath.days(start, end, calendar: cal) + (includeEnd ? (end >= start ? 1 : -1) : 0)
        let diff = DateMath.difference(min(start, end), max(start, end), calendar: cal)
        let work = DateMath.workdays(start, end, region: region, includeStart: includeEnd, calendar: cal)
        Text("\(abs(days).formatted()) day\(abs(days) == 1 ? "" : "s")")
            .font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
        ValueRow("In years, months, days", ymd(diff))
        ValueRow("Weeks", "\(abs(days) / 7) weeks \(abs(days) % 7) days")
        ValueRow("Working days", "\(abs(work)) (\(region == .none ? "Mon–Fri" : "Mon–Fri without \(region.title) holidays"))")
        ValueRow("Weekend days", "\(weekendDays(start, end))")
        ValueRow("Hours", (abs(days) * 24).formatted())
        if end < start { HintText("The end date is before the start date.") }
        CopyButton("\(start.formatted(date: .long, time: .omitted)) to \(end.formatted(date: .long, time: .omitted)): \(abs(days)) days, \(abs(work)) working days")
    }

    @ViewBuilder private var addResult: some View {
        let n = subtract ? -amount : amount
        let result = addDate(n)
        Text(result.formatted(date: .complete, time: .omitted))
            .font(.title2.weight(.bold))
        infoResult(result)
        if unit == .workdays { HintText("Skips weekends\(region == .none ? "" : " and \(region.title) public holidays").") }
        CopyButton(result.formatted(date: .long, time: .omitted))
    }

    private func addDate(_ n: Int) -> Date {
        switch unit {
        case .days: cal.date(byAdding: .day, value: n, to: start) ?? start
        case .weeks: cal.date(byAdding: .day, value: n * 7, to: start) ?? start
        case .months: cal.date(byAdding: .month, value: n, to: start) ?? start
        case .years: cal.date(byAdding: .year, value: n, to: start) ?? start
        case .workdays: DateMath.addWorkdays(n, to: start, region: region, calendar: cal)
        }
    }

    @ViewBuilder private var ageResult: some View {
        let a = DateMath.age(born: birthday.wrappedValue, on: Date(), calendar: cal)
        Text("\(a.years) years").font(.system(size: 38, weight: .bold, design: .rounded))
        ValueRow("Exactly", "\(a.years) years, \(a.months) months, \(a.days) days")
        ValueRow("Days alive", a.totalDays.formatted())
        ValueRow("Weeks alive", (a.totalDays / 7).formatted())
        ValueRow("Born on a", birthday.wrappedValue.formatted(.dateTime.weekday(.wide)))
        ValueRow("Next birthday", a.daysToBirthday == 0 ? "Today! Turning \(a.turning)" :
                    "\(a.nextBirthday.formatted(.dateTime.weekday(.wide).day().month(.wide).year())), in \(a.daysToBirthday) days (turning \(a.turning))")
    }

    @ViewBuilder private func infoResult(_ d: Date) -> some View {
        let w = DateMath.isoWeek(d, calendar: cal)
        let year = cal.component(.year, from: d)
        let hol = DateMath.holidays(year, region: region, calendar: cal).first { cal.isDate($0.date, inSameDayAs: d) }
        ValueRow("Weekday", d.formatted(.dateTime.weekday(.wide)))
        ValueRow("Calendar week (ISO)", "\(w.week) of \(String(w.year))")
        ValueRow("Day of year", "\(DateMath.dayOfYear(d, calendar: cal)) of \(DateMath.isLeapYear(year) ? 366 : 365)")
        ValueRow("Quarter", "Q\((cal.component(.month, from: d) - 1) / 3 + 1)")
        if let hol { ValueRow("Public holiday", hol.name) }
        let fromToday = DateMath.days(Date(), d, calendar: cal)
        ValueRow("From today", fromToday == 0 ? "Today" : fromToday > 0 ? "in \(fromToday) days" : "\(-fromToday) days ago")
        ValueRow("Unix time", String(Int(cal.startOfDay(for: d).timeIntervalSince1970)))
    }

    private func ymd(_ c: DateComponents) -> String {
        var parts: [String] = []
        if let y = c.year, y != 0 { parts.append("\(y) year\(y == 1 ? "" : "s")") }
        if let m = c.month, m != 0 { parts.append("\(m) month\(m == 1 ? "" : "s")") }
        let d = c.day ?? 0
        if d != 0 || parts.isEmpty { parts.append("\(d) day\(d == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }

    private func weekendDays(_ a: Date, _ b: Date) -> Int {
        let total = abs(DateMath.days(a, b, calendar: cal))
        let work = abs(DateMath.workdays(a, b, region: .none, calendar: cal))
        return total - work
    }
}
