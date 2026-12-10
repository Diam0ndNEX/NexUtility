import Foundation

public enum MoneyMath {
    /// Future value of a start amount plus a contribution every month, compounded monthly.
    public static func futureValue(start: Double, monthly: Double, annualRatePct: Double, years: Double) -> Double {
        let n = years * 12, r = annualRatePct / 100 / 12
        if r == 0 { return start + monthly * n }
        let f = pow(1 + r, n)
        return start * f + monthly * (f - 1) / r
    }

    /// Monthly saving needed to reach a goal.
    public static func monthlyForGoal(goal: Double, start: Double, annualRatePct: Double, years: Double) -> Double {
        let n = years * 12, r = annualRatePct / 100 / 12
        guard n > 0 else { return .nan }
        if r == 0 { return (goal - start) / n }
        let f = pow(1 + r, n)
        return (goal - start * f) * r / (f - 1)
    }

    public static func cagr(start: Double, end: Double, years: Double) -> Double {
        pow(end / start, 1 / years) - 1
    }
}

extension CalculatorGroup {
    public static let money = CalculatorGroup(calculators: [
        Calculator("compound", "Savings and Compound Interest", symbol: "chart.line.uptrend.xyaxis",
                   footnote: "Compounded monthly, contributions at the end of each month, before tax (Austrian KESt on interest is 25%).",
                   fields: [.number("start", "Start amount", unit: "€", 5000), .number("monthly", "Every month", unit: "€", 200),
                            .number("rate", "Yearly return", unit: "%", 4), .number("years", "Years", 20, range: 0...100),
                            .number("tax", "Tax on gains", unit: "%", 0)]) { v in
            let fv = MoneyMath.futureValue(start: v["start"], monthly: v["monthly"], annualRatePct: v["rate"], years: v["years"])
            let paid = v["start"] + v["monthly"] * v["years"] * 12
            let gains = fv - paid
            let after = paid + gains * (1 - v["tax"] / 100)
            var out: [CalcOutput] = [.money("Balance", v["tax"] > 0 ? after : fv, primary: true), .money("You put in", paid),
                                     .money("Growth", v["tax"] > 0 ? gains * (1 - v["tax"] / 100) : gains)]
            if v["tax"] > 0 { out.append(.money("Before tax", fv)) }
            return out
        },
        Calculator("goal", "Savings Goal", symbol: "target",
                   fields: [.number("goal", "Goal", unit: "€", 20000), .number("start", "Already saved", unit: "€", 2000),
                            .number("rate", "Yearly return", unit: "%", 2), .number("years", "Years", 5)]) { v in
            let m = MoneyMath.monthlyForGoal(goal: v["goal"], start: v["start"], annualRatePct: v["rate"], years: v["years"])
            if m <= 0 { return [.note("Your savings already reach the goal with this return.")] }
            return [.money("Save every month", m, primary: true), .money("Total you put in", v["start"] + m * v["years"] * 12)]
        },
        Calculator("inflation", "Inflation", symbol: "arrow.down.right.circle",
                   fields: [.number("amount", "Amount today", unit: "€", 1000), .number("rate", "Inflation per year", unit: "%", 3),
                            .number("years", "Years", 10)]) { v in
            let f = pow(1 + v["rate"] / 100, v["years"])
            return [.money("Buys what this buys today", v["amount"] / f, primary: true),
                    .money("Needed then for the same", v["amount"] * f),
                    .value("Loss of buying power", (1 - 1 / f) * 100, "%", decimals: 1)]
        },
        Calculator("salary", "Salary Converter", symbol: "eurosign.circle",
                   footnote: "Austrian salaries are usually paid 14 times a year. Gross amounts; taxes not included.",
                   fields: [.number("amount", "Amount", unit: "€", 3500),
                            .choice("per", "Per", [CalcChoice("Hour", 0), CalcChoice("Month", 1), CalcChoice("Year", 2)], 1),
                            .number("hours", "Hours per week", 38.5), .choice("payments", "Payments per year", [CalcChoice("14 (Austria)", 14), CalcChoice("12", 12), CalcChoice("13", 13)])]) { v in
            let weeksPerYear = 52.0, hoursYear = v["hours"] * weeksPerYear
            let year: Double
            switch Int(v["per"]) {
            case 0: year = v["amount"] * hoursYear
            case 1: year = v["amount"] * v["payments"]
            default: year = v["amount"]
            }
            return [.money("Per year", year, primary: true), .money("Per payment (\(Int(v["payments"])) a year)", year / v["payments"]),
                    .money("Per month (spread over 12)", year / 12), .money("Per week", year / weeksPerYear),
                    .money("Per hour", hoursYear > 0 ? year / hoursYear : .nan), .money("Per working day", year / (weeksPerYear * 5))]
        },
        Calculator("roi", "Return and Growth Rate", symbol: "chart.bar.xaxis",
                   fields: [.number("start", "Invested", unit: "€", 10000), .number("end", "Worth now", unit: "€", 14500), .number("years", "Years", 4)]) { v in
            guard v["start"] > 0 else { return [.warning("The invested amount must be above zero.")] }
            let roi = (v["end"] - v["start"]) / v["start"] * 100
            var out: [CalcOutput] = [.value("Total return", roi, "%", decimals: 2, primary: true), .money("Profit", v["end"] - v["start"])]
            if v["years"] > 0, v["end"] > 0 { out.append(.value("Per year (CAGR)", MoneyMath.cagr(start: v["start"], end: v["end"], years: v["years"]) * 100, "%", decimals: 2)) }
            return out
        },
        Calculator("margin", "Margin and Markup", symbol: "tag.circle",
                   fields: [.number("cost", "Cost", unit: "€", 60), .number("price", "Selling price (net)", unit: "€", 100)]) { v in
            guard v["price"] > 0, v["cost"] > 0 else { return [.warning("Enter cost and price.")] }
            let profit = v["price"] - v["cost"]
            return [.value("Margin", profit / v["price"] * 100, "%", decimals: 2, primary: true),
                    .value("Markup", profit / v["cost"] * 100, "%", decimals: 2), .money("Profit", profit)]
        },
        Calculator("break-even", "Break-even", symbol: "scale.3d",
                   fields: [.number("fixed", "Fixed costs", unit: "€", 5000), .number("price", "Price per unit", unit: "€", 25),
                            .number("variable", "Cost per unit", unit: "€", 10)]) { v in
            let contribution = v["price"] - v["variable"]
            guard contribution > 0 else { return [.warning("The price must be higher than the cost per unit.")] }
            let units = v["fixed"] / contribution
            return [.value("Units to break even", units.rounded(.up), decimals: 0, primary: true), .money("Revenue at break-even", units.rounded(.up) * v["price"]),
                    .money("Profit per unit", contribution)]
        },
    ])
}
