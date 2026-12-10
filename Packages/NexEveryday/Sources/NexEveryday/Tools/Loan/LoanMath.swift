import Foundation

public enum PaymentFrequency: String, Codable, CaseIterable, Sendable, Identifiable {
    case monthly, biweekly, weekly, quarterly, yearly
    public var id: String { rawValue }
    public var perYear: Int {
        switch self {
        case .monthly: 12
        case .biweekly: 26
        case .weekly: 52
        case .quarterly: 4
        case .yearly: 1
        }
    }
    public var title: String { rawValue.capitalized }
    public var noun: String {
        switch self {
        case .monthly: "month"
        case .biweekly: "two weeks"
        case .weekly: "week"
        case .quarterly: "quarter"
        case .yearly: "year"
        }
    }
    func advance(_ date: Date, by n: Int, calendar: Calendar) -> Date {
        switch self {
        case .monthly: calendar.date(byAdding: .month, value: n, to: date) ?? date
        case .quarterly: calendar.date(byAdding: .month, value: 3 * n, to: date) ?? date
        case .yearly: calendar.date(byAdding: .year, value: n, to: date) ?? date
        case .biweekly: calendar.date(byAdding: .day, value: 14 * n, to: date) ?? date
        case .weekly: calendar.date(byAdding: .day, value: 7 * n, to: date) ?? date
        }
    }
}

public struct LoanInput: Codable, Hashable, Sendable {
    public var principal: Decimal = 250_000
    public var annualRate: Decimal = 3.5        // percent
    public var years: Int = 25
    public var extraMonths: Int = 0
    public var frequency: PaymentFrequency = .monthly
    public var extraPayment: Decimal = 0         // every period
    public var lumpSum: Decimal = 0
    public var lumpSumPeriod: Int = 12
    public var startDate = Date()
    public var fees: Decimal = 0                 // one-off fees, for the effective rate
    public init() {}

    public var periods: Int { max(1, years * frequency.perYear + extraMonths * frequency.perYear / 12) }
    public var periodicRate: Decimal { annualRate / 100 / Decimal(frequency.perYear) }
}

public struct AmortizationRow: Hashable, Sendable, Identifiable {
    public var id: Int { period }
    public let period: Int
    public let date: Date
    public let payment: Decimal
    public let principal: Decimal
    public let interest: Decimal
    public let extra: Decimal
    public let balance: Decimal
}

public struct YearSummary: Hashable, Sendable, Identifiable {
    public var id: Int { year }
    public let year: Int
    public let principal: Decimal
    public let interest: Decimal
    public let balance: Decimal
}

public struct LoanResult: Sendable {
    public let payment: Decimal
    public let rows: [AmortizationRow]
    public let totalInterest: Decimal
    public let totalPaid: Decimal
    public let payoffDate: Date
    /// Interest and periods without any extra payments, for comparison.
    public let baselineInterest: Decimal
    public let baselinePeriods: Int
    public var periodsUsed: Int { rows.count }
    public var interestSaved: Decimal { baselineInterest - totalInterest }
    public var periodsSaved: Int { baselinePeriods - rows.count }

    public func years(calendar: Calendar = .current) -> [YearSummary] {
        var out: [YearSummary] = []
        var byYear: [Int: (Decimal, Decimal, Decimal)] = [:]
        var order: [Int] = []
        for r in rows {
            let y = calendar.component(.year, from: r.date)
            if byYear[y] == nil { order.append(y); byYear[y] = (0, 0, 0) }
            byYear[y]!.0 += r.principal + r.extra
            byYear[y]!.1 += r.interest
            byYear[y]!.2 = r.balance
        }
        for y in order { let v = byYear[y]!; out.append(YearSummary(year: y, principal: v.0, interest: v.1, balance: v.2)) }
        return out
    }
}

public enum LoanError: LocalizedError, Equatable {
    case invalid(String)
    case neverPaidOff
    public var errorDescription: String? {
        switch self {
        case .invalid(let s): s
        case .neverPaidOff: "This payment doesn't even cover the interest, so the loan would never be paid off."
        }
    }
}

public enum LoanMath {
    static func round2(_ d: Decimal) -> Decimal {
        var v = d, r = Decimal()
        NSDecimalRound(&r, &v, 2, .bankers)
        return r
    }

    static func pow(_ base: Decimal, _ n: Int) -> Decimal {
        // Decimal pow is exact for integer powers; guard huge n.
        Foundation.pow(base, n)
    }

    /// Regular payment for an annuity loan (French amortization).
    public static func payment(principal: Decimal, periodicRate r: Decimal, periods n: Int) -> Decimal {
        guard n > 0 else { return principal }
        if r == 0 { return round2(principal / Decimal(n)) }
        let f = pow(1 + r, n)
        return round2(principal * r * f / (f - 1))
    }

    /// Largest loan that a given payment pays off in n periods.
    public static func principal(payment: Decimal, periodicRate r: Decimal, periods n: Int) -> Decimal {
        guard n > 0 else { return 0 }
        if r == 0 { return round2(payment * Decimal(n)) }
        let f = pow(1 + r, n)
        return round2(payment * (f - 1) / (r * f))
    }

    /// Number of periods a payment needs, or nil if it never pays off.
    public static func periods(principal: Decimal, payment: Decimal, periodicRate r: Decimal) -> Int? {
        guard payment > 0 else { return nil }
        if r == 0 { return Int((principal / payment as NSDecimalNumber).doubleValue.rounded(.up)) }
        let p = (principal as NSDecimalNumber).doubleValue, a = (payment as NSDecimalNumber).doubleValue, rr = (r as NSDecimalNumber).doubleValue
        guard a > p * rr else { return nil }
        let n = -Foundation.log(1 - rr * p / a) / Foundation.log(1 + rr)
        let nearest = n.rounded()
        return abs(n - nearest) < 1e-6 ? Int(nearest) : Int(n.rounded(.up))
    }

    public static func schedule(_ input: LoanInput, payment fixed: Decimal? = nil, calendar: Calendar = .current) throws -> LoanResult {
        guard input.principal > 0 else { throw LoanError.invalid("Enter the loan amount.") }
        guard input.annualRate >= 0, input.annualRate < 100 else { throw LoanError.invalid("Interest rate must be between 0 and 100%.") }
        let r = input.periodicRate
        let n = input.periods
        let pay = fixed ?? payment(principal: input.principal, periodicRate: r, periods: n)
        if r > 0 && pay <= round2(input.principal * r) && input.extraPayment <= 0 { throw LoanError.neverPaidOff }

        func run(extra: Bool) -> [AmortizationRow] {
            var rows: [AmortizationRow] = []
            var balance = input.principal
            var k = 1
            let cap = max(n, 1) * 4 + 1200
            while balance > 0 && k <= cap {
                let interest = round2(balance * r)
                var principalPart = pay - interest
                // The last planned payment clears the cents left over from rounding the payment.
                if principalPart > balance || (fixed == nil && k == n) { principalPart = balance }
                var extraPart: Decimal = 0
                if extra {
                    extraPart = input.extraPayment
                    if k == input.lumpSumPeriod { extraPart += input.lumpSum }
                    if extraPart > balance - principalPart { extraPart = max(0, balance - principalPart) }
                }
                if principalPart <= 0 && extraPart <= 0 { break }
                balance -= principalPart + extraPart
                let date = input.frequency.advance(input.startDate, by: k, calendar: calendar)
                rows.append(AmortizationRow(period: k, date: date, payment: principalPart + interest, principal: principalPart,
                                            interest: interest, extra: extraPart, balance: max(0, balance)))
                k += 1
            }
            return rows
        }

        let rows = run(extra: true)
        let base = (input.extraPayment > 0 || input.lumpSum > 0) ? run(extra: false) : rows
        if rows.last.map({ $0.balance > 0 }) ?? true { throw LoanError.neverPaidOff }
        let interest = rows.reduce(Decimal(0)) { $0 + $1.interest }
        let paid = rows.reduce(Decimal(0)) { $0 + $1.payment + $1.extra }
        return LoanResult(payment: pay, rows: rows, totalInterest: interest, totalPaid: paid,
                          payoffDate: rows.last?.date ?? input.startDate,
                          baselineInterest: base.reduce(Decimal(0)) { $0 + $1.interest }, baselinePeriods: base.count)
    }

    /// Effective annual rate (APR-like, with one-off fees spread over the loan), by solving for the rate.
    public static func effectiveRate(principal: Decimal, fees: Decimal, payment: Decimal, periods: Int, perYear: Int) -> Double? {
        let net = (principal - fees as NSDecimalNumber).doubleValue
        let a = (payment as NSDecimalNumber).doubleValue
        guard net > 0, a > 0, periods > 0 else { return nil }
        var lo = 0.0, hi = 1.0
        func pv(_ r: Double) -> Double { r == 0 ? a * Double(periods) : a * (1 - Foundation.pow(1 + r, -Double(periods))) / r }
        if pv(0) < net { return nil }
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            if pv(mid) > net { lo = mid } else { hi = mid }
        }
        return (Foundation.pow(1 + lo, Double(perYear)) - 1) * 100
    }

    public static func csv(_ result: LoanResult, currency: String) -> String {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withFullDate]
        var s = "Period,Date,Payment,Principal,Interest,Extra,Balance (\(currency))\n"
        for r in result.rows {
            s += "\(r.period),\(df.string(from: r.date)),\(r.payment),\(r.principal),\(r.interest),\(r.extra),\(r.balance)\n"
        }
        return s
    }
}
