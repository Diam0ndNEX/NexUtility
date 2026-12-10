import SwiftUI
import Charts
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Everyday › Loan and Mortgage Calculator.
public enum LoanTool {
    public static let id = "everyday.loan"
    public static let info = ToolInfo(
        id: id, title: "Loan and Mortgage",
        subtitle: "Monthly payment, how much you can borrow, payoff time, extra payments, amortization table and charts",
        symbol: "house.and.flag", category: .everyday,
        keywords: ["loan", "mortgage", "kredit", "credit", "annuity", "amortization", "interest", "repayment", "payoff",
                   "extra payment", "borrow", "affordability", "apr", "effective rate", "house", "car loan", "finance"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LoanToolView() } }
}

struct LoanToolView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case payment = "Payment", borrow = "Borrow", time = "Payoff time"
        var id: String { rawValue }
    }
    enum TableKind: String, CaseIterable, Identifiable { case yearly = "Yearly", periods = "Every payment"; var id: String { rawValue } }

    @AppStorage("everyday.loan.input") private var stored = Data()
    @State private var input = LoanInput()
    @State private var mode: Mode = .payment
    @State private var targetPayment: Decimal = 1200
    @State private var mortgage = false
    @State private var price: Decimal = 400_000
    @State private var downPayment: Decimal = 80_000
    @State private var purchaseCostsPct: Decimal = 10
    @State private var compare = false
    @State private var compareRate: Decimal = 4
    @State private var compareYears = 30
    @State private var table: TableKind = .yearly
    @State private var csv: String?
    @State private var loaded = false

    private var currency: String { Locale.current.currency?.identifier ?? "EUR" }
    private func money(_ d: Decimal) -> String { d.formatted(.currency(code: currency)) }

    private var effectiveInput: LoanInput {
        var i = input
        if mortgage { i.principal = max(0, price - downPayment) }
        return i
    }

    private var result: Result<LoanResult, Error> {
        var i = effectiveInput
        switch mode {
        case .payment:
            return Result { try LoanMath.schedule(i) }
        case .borrow:
            i.principal = LoanMath.principal(payment: targetPayment, periodicRate: i.periodicRate, periods: i.periods)
            return Result { try LoanMath.schedule(i, payment: targetPayment) }
        case .time:
            guard LoanMath.periods(principal: i.principal, payment: targetPayment, periodicRate: i.periodicRate) != nil else {
                return .failure(LoanError.neverPaidOff)
            }
            return Result { try LoanMath.schedule(i, payment: targetPayment) }
        }
    }

    var body: some View {
        ToolScreen {
            Picker("Calculate", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            if mode == .payment || mode == .time {
                Toggle("Buying a home (price and down payment)", isOn: $mortgage)
                if mortgage {
                    moneyField("Purchase price", $price)
                    moneyField("Down payment", $downPayment)
                    ValueRow("Loan amount", money(max(0, price - downPayment)))
                } else {
                    moneyField("Loan amount", $input.principal)
                }
            }
            if mode != .payment { moneyField("Payment per \(input.frequency.noun)", $targetPayment) }
            percentField("Interest rate (yearly)", $input.annualRate)
            if mode != .time {
                Stepper("Term: \(input.years) years\(input.extraMonths > 0 ? " \(input.extraMonths) months" : "")", value: $input.years, in: 0...50)
                Stepper("Extra months: \(input.extraMonths)", value: $input.extraMonths, in: 0...11)
            }
        } options: {
            Picker("Payments", selection: $input.frequency) { ForEach(PaymentFrequency.allCases) { Text($0.title).tag($0) } }
            DatePicker("First payment", selection: $input.startDate, displayedComponents: .date)
            moneyField("Extra every \(input.frequency.noun)", $input.extraPayment)
            moneyField("One-off extra payment", $input.lumpSum)
            if input.lumpSum > 0 { Stepper("…paid with payment \(input.lumpSumPeriod)", value: $input.lumpSumPeriod, in: 1...600) }
            moneyField("Fees (for the effective rate)", $input.fees)
            if mortgage { percentField("Purchase costs (tax, land register, notary, agent)", $purchaseCostsPct) }
            Toggle("Compare with another offer", isOn: $compare)
            if compare {
                percentField("Other rate", $compareRate)
                Stepper("Other term: \(compareYears) years", value: $compareYears, in: 1...50)
            }
        } result: {
            resultView
        }
        .onAppear(perform: load)
        .onChange(of: input) { if let d = try? JSONEncoder().encode(input) { stored = d } }
        .fileExporter(isPresented: Binding(get: { csv != nil }, set: { if !$0 { csv = nil } }),
                      document: csv.map { LoanCSVDocument(text: $0) }, contentType: .commaSeparatedText,
                      defaultFilename: "Amortization") { _ in csv = nil }
    }

    @ViewBuilder private var resultView: some View {
        switch result {
        case .failure(let e):
            ErrorText(e.localizedDescription)
        case .success(let r):
            let i = effectiveInput
            VStack(alignment: .leading, spacing: 4) {
                Text(headline(r)).font(.caption).foregroundStyle(.secondary)
                Text(headlineValue(r)).font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            ValueRow("Payment", "\(money(r.payment)) per \(i.frequency.noun)")
            if mode == .borrow { ValueRow("You can borrow", money(r.rows.first.map { $0.balance + $0.principal + $0.extra } ?? 0)) }
            ValueRow("Total interest", money(r.totalInterest))
            ValueRow("Total paid", money(r.totalPaid))
            ValueRow("Paid off", "\(r.payoffDate.formatted(.dateTime.month(.wide).year())) (\(durationText(r.periodsUsed, i.frequency)))")
            if r.interestSaved > 0 {
                ValueRow("Extra payments save", "\(money(r.interestSaved)) and \(durationText(r.periodsSaved, i.frequency))")
            }
            if let apr = LoanMath.effectiveRate(principal: r.rows.first.map { $0.balance + $0.principal + $0.extra } ?? i.principal,
                                                fees: i.fees, payment: r.payment, periods: r.periodsUsed, perYear: i.frequency.perYear),
               i.fees > 0 {
                ValueRow("Effective yearly rate", String(format: "%.3f %%", apr))
            }
            if mortgage {
                let costs = price * purchaseCostsPct / 100
                ValueRow("Purchase costs", money(costs))
                ValueRow("Cash needed up front", money(downPayment + costs))
                if price > 0 {
                    let ltv = ((price - downPayment) / price * 100 as NSDecimalNumber).doubleValue
                    ValueRow("Loan to value", String(format: "%.0f %%", ltv))
                }
            }
            if compare { compareView(r) }
            chart(r)
            Picker("Table", selection: $table) { ForEach(TableKind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            amortizationTable(r)
            HStack {
                Button { csv = LoanMath.csv(r, currency: currency) } label: { Label("Export CSV", systemImage: "tablecells") }
                Spacer()
                CopyButton(summaryText(r), title: "Copy Summary")
            }
            .buttonStyle(.borderless)
        }
    }

    private var compareInput: LoanInput {
        var other = effectiveInput
        other.annualRate = compareRate
        other.years = compareYears
        other.extraMonths = 0
        return other
    }

    private func headline(_ r: LoanResult) -> String {
        switch mode {
        case .payment: "Payment per \(input.frequency.noun)"
        case .borrow: "You can borrow"
        case .time: "Paid off in"
        }
    }

    private func headlineValue(_ r: LoanResult) -> String {
        switch mode {
        case .payment: money(r.payment)
        case .borrow: money(r.rows.first.map { $0.balance + $0.principal + $0.extra } ?? 0)
        case .time: durationText(r.periodsUsed, input.frequency)
        }
    }

    @ViewBuilder private func compareView(_ r: LoanResult) -> some View {
        if let o = try? LoanMath.schedule(compareInput) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Other offer: \(compareRate.formatted())% over \(compareYears) years").font(.subheadline.weight(.semibold))
                ValueRow("Payment", money(o.payment))
                ValueRow("Total interest", money(o.totalInterest))
                let diff = o.totalInterest - r.totalInterest
                Text(diff > 0 ? "This offer costs \(money(diff)) less interest." : diff < 0 ? "The other offer costs \(money(-diff)) less interest." : "Same interest.")
                    .font(.callout).foregroundStyle(diff >= 0 ? .green : .orange)
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder private func chart(_ r: LoanResult) -> some View {
        let years = r.years()
        if years.count > 1 {
            Chart {
                ForEach(years) { y in
                    BarMark(x: .value("Year", String(y.year)), y: .value("Amount", (y.principal as NSDecimalNumber).doubleValue))
                        .foregroundStyle(by: .value("Part", "Principal"))
                    BarMark(x: .value("Year", String(y.year)), y: .value("Amount", (y.interest as NSDecimalNumber).doubleValue))
                        .foregroundStyle(by: .value("Part", "Interest"))
                }
            }
            .chartForegroundStyleScale(["Principal": Color.accentColor, "Interest": Color.orange])
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
            .frame(height: 180)
            .accessibilityLabel("Principal and interest per year")
            Chart(years) { y in
                AreaMark(x: .value("Year", y.year), y: .value("Balance", (y.balance as NSDecimalNumber).doubleValue))
                    .foregroundStyle(Color.accentColor.opacity(0.25))
                LineMark(x: .value("Year", y.year), y: .value("Balance", (y.balance as NSDecimalNumber).doubleValue))
            }
            .chartXScale(domain: (years.first?.year ?? 0)...(years.last?.year ?? 1))
            .frame(height: 140)
            .accessibilityLabel("Remaining balance over time")
        }
    }

    @ViewBuilder private func amortizationTable(_ r: LoanResult) -> some View {
        switch table {
        case .yearly:
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Text("Year"); Text("Principal"); Text("Interest"); Text("Balance") }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(r.years()) { y in
                    GridRow {
                        Text(String(y.year)); Text(money(y.principal)); Text(money(y.interest)); Text(money(y.balance))
                    }
                    .font(.caption.monospacedDigit())
                }
            }
        case .periods:
            let rows = Array(r.rows.prefix(600))
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow { Text("#"); Text("Date"); Text("Interest"); Text("Principal"); Text("Balance") }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text("\(row.period)")
                        Text(row.date.formatted(.dateTime.month(.abbreviated).year(.twoDigits)))
                        Text(money(row.interest))
                        Text(money(row.principal + row.extra))
                        Text(money(row.balance))
                    }
                    .font(.caption2.monospacedDigit())
                }
            }
            if r.rows.count > 600 { HintText("Showing the first 600 payments. Export CSV for all.") }
        }
    }

    private func durationText(_ periods: Int, _ f: PaymentFrequency) -> String {
        let months = periods * 12 / f.perYear
        let y = months / 12, m = months % 12
        switch (y, m) {
        case (0, _): return "\(m) month\(m == 1 ? "" : "s")"
        case (_, 0): return "\(y) year\(y == 1 ? "" : "s")"
        default: return "\(y) y \(m) m"
        }
    }

    private func summaryText(_ r: LoanResult) -> String {
        let i = effectiveInput
        return """
        Loan \(money(r.rows.first.map { $0.balance + $0.principal + $0.extra } ?? i.principal)) at \(i.annualRate.formatted())%
        Payment \(money(r.payment)) per \(i.frequency.noun), \(r.periodsUsed) payments
        Total interest \(money(r.totalInterest)), total paid \(money(r.totalPaid))
        Paid off \(r.payoffDate.formatted(date: .abbreviated, time: .omitted))
        """
    }

    private func moneyField(_ title: String, _ value: Binding<Decimal>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
        }
    }

    private func percentField(_ title: String, _ value: Binding<Decimal>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 2) {
                TextField(title, value: value, format: .number.precision(.fractionLength(0...3)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                Text("%").foregroundStyle(.secondary)
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if DemoMode.isActive {
            mortgage = true; price = 420_000; downPayment = 90_000
            input.annualRate = 3.4; input.years = 25; input.extraPayment = 150
            return
        }
        if let i = try? JSONDecoder().decode(LoanInput.self, from: stored) { input = i }
    }
}

struct LoanCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? "" }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
