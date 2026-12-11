import AppIntents
import Foundation

// Shortcuts actions for the everyday group.

struct DaysBetweenIntent: AppIntent {
    static let title: LocalizedStringResource = "Days Between Dates"
    static let description = IntentDescription("Counts the days, or the working days without weekends and Austrian public holidays, between two dates.")
    @Parameter(title: "From") var from: Date
    @Parameter(title: "To") var to: Date
    @Parameter(title: "Working days only", default: false) var workdays: Bool
    func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let cal = DateMath.calendar()
        return .result(value: workdays ? DateMath.workdays(from, to, region: .austria, calendar: cal) : DateMath.days(from, to, calendar: cal))
    }
}

struct AddWorkdaysIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Working Days"
    static let description = IntentDescription("Adds working days to a date, skipping weekends and Austrian public holidays.")
    @Parameter(title: "Date") var date: Date
    @Parameter(title: "Working days", default: 10) var days: Int
    func perform() async throws -> some IntentResult & ReturnsValue<Date> {
        .result(value: DateMath.addWorkdays(days, to: date, region: .austria, calendar: DateMath.calendar()))
    }
}

struct LoanPaymentIntent: AppIntent {
    static let title: LocalizedStringResource = "Loan Payment"
    static let description = IntentDescription("Monthly payment for a loan with fixed interest.")
    @Parameter(title: "Amount") var amount: Double
    @Parameter(title: "Yearly interest (%)") var rate: Double
    @Parameter(title: "Years", default: 25) var years: Int
    func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let p = LoanMath.payment(principal: Decimal(amount), periodicRate: Decimal(rate) / 1200, periods: max(1, years * 12))
        return .result(value: (p as NSDecimalNumber).doubleValue)
    }
}
