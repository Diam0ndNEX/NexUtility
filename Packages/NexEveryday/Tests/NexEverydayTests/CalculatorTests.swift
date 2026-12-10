import Foundation
import Testing
@testable import NexEveryday

@Suite struct LoanTests {
    @Test func annuityPayment() {
        #expect(LoanMath.payment(principal: 250_000, periodicRate: Decimal(string: "0.035")! / 12, periods: 300) == Decimal(string: "1251.56")!)
        #expect(LoanMath.payment(principal: 1200, periodicRate: 0, periods: 12) == 100)
    }

    @Test func reverseCalculations() {
        let r = Decimal(string: "0.03")! / 12
        #expect(LoanMath.principal(payment: 1000, periodicRate: r, periods: 240) == Decimal(string: "180310.91")!)
        #expect(LoanMath.periods(principal: 100_000, payment: 1000, periodicRate: r) == 116)
        #expect(LoanMath.periods(principal: 100_000, payment: 200, periodicRate: r) == nil)
    }

    @Test func scheduleEndsAtZero() throws {
        var i = LoanInput()
        i.principal = 200_000; i.annualRate = 4; i.years = 30
        let r = try LoanMath.schedule(i)
        #expect(r.payment == Decimal(string: "954.83")!)
        #expect(r.rows.count == 360)
        #expect(r.rows.last?.balance == 0)
        let interest = (r.totalInterest as NSDecimalNumber).doubleValue
        #expect(abs(interest - 143_738.8) < 5)
        #expect(r.years().count >= 30)
    }

    @Test func extraPaymentsSaveInterest() throws {
        var i = LoanInput()
        i.principal = 200_000; i.annualRate = 4; i.years = 30; i.extraPayment = 200
        let r = try LoanMath.schedule(i)
        #expect(r.rows.count < 360)
        #expect(r.interestSaved > 30_000)
        #expect(r.periodsSaved == 360 - r.rows.count)
        #expect(r.rows.last?.balance == 0)
    }

    @Test func rejectsPaymentBelowInterest() {
        var i = LoanInput()
        i.principal = 100_000; i.annualRate = 6
        #expect(throws: LoanError.neverPaidOff) { try LoanMath.schedule(i, payment: 400) }
        i.principal = 0
        #expect(throws: (any Error).self) { try LoanMath.schedule(i) }
    }

    @Test func effectiveRateIncludesFees() throws {
        let p = LoanMath.payment(principal: 100_000, periodicRate: Decimal(string: "0.03")! / 12, periods: 120)
        let noFees = try #require(LoanMath.effectiveRate(principal: 100_000, fees: 0, payment: p, periods: 120, perYear: 12))
        let fees = try #require(LoanMath.effectiveRate(principal: 100_000, fees: 2000, payment: p, periods: 120, perYear: 12))
        #expect(abs(noFees - 3.0416) < 0.01)   // 3% nominal compounded monthly
        #expect(fees > noFees + 0.3)
    }

    @Test func csvHasHeaderAndRows() throws {
        var i = LoanInput()
        i.principal = 1200; i.annualRate = 0; i.years = 1
        let csv = LoanMath.csv(try LoanMath.schedule(i), currency: "EUR")
        #expect(csv.split(separator: "\n").count == 13)
    }
}

@Suite struct DateMathTests {
    let cal = DateMath.calendar(TimeZone(identifier: "Europe/Vienna")!)
    func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day))! }

    @Test func easter() {
        #expect(cal.isDate(DateMath.easter(2027, calendar: cal), inSameDayAs: d(2027, 3, 28)))
        #expect(cal.isDate(DateMath.easter(2026, calendar: cal), inSameDayAs: d(2026, 4, 5)))
        #expect(cal.isDate(DateMath.easter(2000, calendar: cal), inSameDayAs: d(2000, 4, 23)))
    }

    @Test func austrianHolidays() {
        let h = DateMath.holidays(2027, region: .austria, calendar: cal)
        #expect(h.count == 13)
        #expect(h.contains { $0.name == "Corpus Christi" && cal.isDate($0.date, inSameDayAs: d(2027, 5, 27)) })
    }

    @Test func workdays() {
        #expect(DateMath.workdays(d(2027, 1, 1), d(2027, 1, 31), region: .austria, calendar: cal) == 19)
        #expect(DateMath.workdays(d(2027, 1, 1), d(2027, 1, 31), region: .none, calendar: cal) == 20)
        #expect(DateMath.workdays(d(2027, 1, 31), d(2027, 1, 1), region: .austria, calendar: cal) == -19)
        #expect(cal.isDate(DateMath.addWorkdays(3, to: d(2026, 12, 24), region: .austria, calendar: cal), inSameDayAs: d(2026, 12, 30)))
        #expect(cal.isDate(DateMath.addWorkdays(-1, to: d(2026, 12, 28), region: .austria, calendar: cal), inSameDayAs: d(2026, 12, 23)))
    }

    @Test func age() {
        let a = DateMath.age(born: d(1990, 2, 28), on: d(2026, 12, 10), calendar: cal)
        #expect(a.years == 36 && a.months == 9 && a.days == 12)
        #expect(a.turning == 37)
        #expect(cal.isDate(a.nextBirthday, inSameDayAs: d(2027, 2, 28)))
        let today = DateMath.age(born: d(2000, 12, 10), on: d(2026, 12, 10), calendar: cal)
        #expect(today.daysToBirthday == 0 && today.turning == 26)
    }

    @Test func weeksAndDays() {
        let w = DateMath.isoWeek(d(2027, 1, 1), calendar: cal)
        #expect(w.week == 53 && w.year == 2026)
        #expect(DateMath.dayOfYear(d(2024, 12, 31), calendar: cal) == 366)
        #expect(DateMath.isLeapYear(2000) && !DateMath.isLeapYear(1900) && DateMath.isLeapYear(2028))
        #expect(DateMath.days(d(2026, 12, 10), d(2027, 12, 10), calendar: cal) == 365)
    }
}

@Suite struct FormulaTests {
    func run(_ group: CalculatorGroup, _ id: String, _ values: [String: Double] = [:]) -> [CalcOutput] {
        group.calculator(id)!.run(values)
    }

    @Test func everyCalculatorRunsWithDefaults() {
        let groups: [CalculatorGroup] = [.health, .percent, .shopping, .money, .engineering, .home, .work]
        var ids = Set<String>()
        for g in groups {
            for c in g.calculators {
                let out = c.run([:])
                #expect(!out.isEmpty, "\(c.id)")
                #expect(!out.contains { $0.style == .warning }, "\(c.id) warns on its own example values")
                #expect(!out.contains { $0.text.contains("nan") || $0.text.contains("inf") }, "\(c.id)")
                ids.insert(c.id)
            }
        }
        #expect(ids.count == groups.reduce(0) { $0 + $1.calculators.count }, "calculator ids are unique")
    }

    @Test func health() {
        #expect(abs(HealthMath.bmi(weightKg: 70, heightCm: 175) - 22.857) < 0.001)
        #expect(HealthMath.bmiCategory(22.9) == "Normal weight")
        #expect(HealthMath.bmr(weightKg: 70, heightCm: 175, age: 30, male: true) == 1648.75)
        #expect(abs(HealthMath.navyBodyFat(male: true, heightCm: 178, neckCm: 38, waistCm: 86, hipCm: 0) - 17.204) < 0.01)
    }

    @Test func money() {
        #expect(abs(MoneyMath.futureValue(start: 5000, monthly: 200, annualRatePct: 4, years: 20) - 84_467.84) < 0.5)
        let m = MoneyMath.monthlyForGoal(goal: 12_000, start: 0, annualRatePct: 0, years: 1)
        #expect(m == 1000)
        #expect(abs(MoneyMath.cagr(start: 100, end: 121, years: 2) - 0.1) < 1e-9)
    }

    @Test func electronics() throws {
        let s = try #require(ElectricMath.ohm(volts: 12, amps: 0.5, ohms: nil, watts: nil))
        #expect(s.r == 24 && s.p == 6)
        let t = try #require(ElectricMath.ohm(volts: nil, amps: nil, ohms: 100, watts: 1))
        #expect(abs(t.v - 10) < 1e-9)
        #expect(ElectricMath.parallel([100, 100]) == 50)
        #expect(ElectricMath.nearestE24(150) == 150)
        #expect(abs(ElectricMath.nearestE24(155) - 160) < 1e-9)
        #expect(ElectricMath.colorBands(4700) == ["Yellow", "Violet", "Red", "Gold (±5%)"])
        #expect(ElectricMath.colorBands(47) == ["Yellow", "Violet", "Black", "Gold (±5%)"])
        #expect(ElectricMath.colorBands(4.7)?[2] == "Gold")
        #expect(ElectricMath.formatOhms(2200) == CalcFormat.number(2.2, decimals: 3) + " kΩ")
    }

    @Test func percentAndShopping() {
        #expect(run(.percent, "percent-of", ["p": 20, "y": 150]).first?.text == CalcFormat.number(30, decimals: 4))
        #expect(run(.percent, "reverse-percent", ["x": 120, "p": 20]).first?.text == CalcFormat.number(100, decimals: 4))
        #expect(run(.percent, "what-percent", ["y": 0]).first?.style == .warning)
        let split = run(.shopping, "bill-split", ["total": 90, "tip": 10, "people": 3, "round": 0])
        #expect(split.first?.text == CalcFormat.money(33))
        let unit = run(.shopping, "unit-price", ["p1": 2, "q1": 500, "p2": 3, "q2": 1000, "p3": 0, "q3": 0, "per": 1000])
        #expect(unit.first?.text.hasPrefix("B:") == true)
    }
}
