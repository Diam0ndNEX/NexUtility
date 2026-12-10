import Foundation

extension CalculatorGroup {
    /// Percentages and quick everyday math.
    public static let percent = CalculatorGroup(calculators: [
        Calculator("percent-of", "X% of Y", symbol: "percent",
                   fields: [.number("p", "Percent", unit: "%", 20), .number("y", "Of", 150)]) { v in
            [.value("Result", v["p"] / 100 * v["y"], decimals: 4, primary: true)]
        },
        Calculator("what-percent", "X is what % of Y", symbol: "questionmark.circle",
                   fields: [.number("x", "Value", 30), .number("y", "Of", 150)]) { v in
            guard v["y"] != 0 else { return [.warning("Y can't be zero.")] }
            return [.value("Share", v["x"] / v["y"] * 100, "%", decimals: 4, primary: true)]
        },
        Calculator("change", "Percent Change", symbol: "arrow.up.right",
                   fields: [.number("from", "From", 80), .number("to", "To", 100)]) { v in
            guard v["from"] != 0 else { return [.warning("The starting value can't be zero.")] }
            let c = (v["to"] - v["from"]) / abs(v["from"]) * 100
            let pts = v["to"] - v["from"]
            return [.value(c >= 0 ? "Increase" : "Decrease", abs(c), "%", decimals: 4, primary: true),
                    .value("Difference", pts, decimals: 4),
                    .value("Percent difference (symmetric)", abs(pts) / ((v["from"] + v["to"]) / 2) * 100, "%", decimals: 4)]
        },
        Calculator("add-percent", "Add or Remove %", symbol: "plus.forwardslash.minus",
                   fields: [.number("x", "Value", 100), .number("p", "Percent", unit: "%", 20)]) { v in
            [.value("Plus \(CalcFormat.number(v["p"]))%", v["x"] * (1 + v["p"] / 100), decimals: 4, primary: true),
             .value("Minus \(CalcFormat.number(v["p"]))%", v["x"] * (1 - v["p"] / 100), decimals: 4)]
        },
        Calculator("reverse-percent", "Before the % Was Added", symbol: "arrow.uturn.backward",
                   footnote: "For example the price before 20% VAT, or the salary before a raise.",
                   fields: [.number("x", "Final value", 120), .number("p", "Percent that was added", unit: "%", 20)]) { v in
            let base = v["x"] / (1 + v["p"] / 100)
            return [.value("Original value", base, decimals: 4, primary: true), .value("The added part", v["x"] - base, decimals: 4)]
        },
        Calculator("rule-of-three", "Rule of Three", symbol: "equal.square",
                   footnote: "A is to B as C is to X.",
                   fields: [.number("a", "A", 3), .number("b", "B", 6), .number("c", "C", 5), .toggle("inverse", "Inverse proportion")]) { v in
            guard v["a"] != 0, v["c"] != 0 else { return [.warning("A and C can't be zero.")] }
            let x = v.flag("inverse") ? v["a"] * v["b"] / v["c"] : v["b"] * v["c"] / v["a"]
            return [.value("X", x, decimals: 6, primary: true)]
        },
        Calculator("ratio", "Aspect Ratio", symbol: "aspectratio",
                   fields: [.number("w", "Width", 1920), .number("h", "Height", 1080), .number("newW", "New width", 1280)]) { v in
            let g = gcd(Int(v["w"].rounded()), Int(v["h"].rounded()))
            guard g > 0, v["w"] > 0 else { return [.warning("Enter a width and a height.")] }
            return [CalcOutput("Ratio", "\(Int(v["w"].rounded()) / g):\(Int(v["h"].rounded()) / g)", style: .primary),
                    .value("Decimal", v["w"] / v["h"], decimals: 4),
                    .value("Height for new width", v["newW"] * v["h"] / v["w"], decimals: 2)]
        },
        Calculator("average", "Grade Average", symbol: "graduationcap",
                   footnote: "Weighted average of up to five values (weight 0 skips a row).",
                   fields: (1...5).flatMap { i in [CalcField.number("v\(i)", "Value \(i)", Double([2, 1, 3, 2, 1][i - 1])),
                                                   CalcField.number("w\(i)", "Weight \(i)", i <= 3 ? 1 : 0)] }) { v in
            let pairs = (1...5).map { (v["v\($0)"], v["w\($0)"]) }.filter { $0.1 > 0 }
            let w = pairs.reduce(0) { $0 + $1.1 }
            guard w > 0 else { return [.warning("Give at least one row a weight.")] }
            return [.value("Average", pairs.reduce(0) { $0 + $1.0 * $1.1 } / w, decimals: 3, primary: true)]
        },
    ])

    /// Shopping, bills and splitting.
    public static let shopping = CalculatorGroup(calculators: [
        Calculator("bill-split", "Split a Bill", symbol: "person.3",
                   fields: [.number("total", "Bill", unit: "€", 84.5), .number("tip", "Tip", unit: "%", 10), .integer("people", "People", 3, range: 1...100),
                            .toggle("round", "Round each share up")]) { v in
            let people = max(1, v["people"])
            let tip = v["total"] * v["tip"] / 100
            var share = (v["total"] + tip) / people
            if v.flag("round") { share = share.rounded(.up) }
            return [.money("Each person pays", share, primary: true), .money("Tip", tip), .money("Total with tip", v["total"] + tip),
                    v.flag("round") ? .money("Extra from rounding", share * people - v["total"] - tip) : .note("")].filter { !($0.style == .note && $0.text.isEmpty) }
        },
        Calculator("unit-price", "Unit Price", symbol: "cart",
                   footnote: "Compare packs of different sizes. Use the same unit for every item (g, ml, pieces…).",
                   fields: [.number("p1", "Price A", unit: "€", 2.49), .number("q1", "Amount A", 500),
                            .number("p2", "Price B", unit: "€", 3.99), .number("q2", "Amount B", 1000),
                            .number("p3", "Price C", unit: "€", 0), .number("q3", "Amount C", 0),
                            .number("per", "Price per", 1000)]) { v in
            let items = (1...3).compactMap { i -> (String, Double)? in
                let p = v["p\(i)"], q = v["q\(i)"]
                guard p > 0, q > 0 else { return nil }
                return (["A", "B", "C"][i - 1], p / q * v["per"])
            }
            guard let best = items.min(by: { $0.1 < $1.1 }) else { return [.warning("Enter a price and an amount for at least one item.")] }
            var out: [CalcOutput] = [CalcOutput("Cheapest", "\(best.0): \(CalcFormat.money(best.1)) per \(CalcFormat.number(v["per"]))", style: .primary)]
            for it in items {
                let more = (it.1 / best.1 - 1) * 100
                out.append(CalcOutput("\(it.0) per \(CalcFormat.number(v["per"]))", CalcFormat.money(it.1) + (more > 0.05 ? "  (+\(CalcFormat.number(more, decimals: 1))%)" : "")))
            }
            return out
        },
        Calculator("discount", "Discount", symbol: "tag",
                   fields: [.number("price", "Price", unit: "€", 79.99), .number("d1", "Discount", unit: "%", 30),
                            .number("d2", "Extra discount on top", unit: "%", 0)]) { v in
            let after = v["price"] * (1 - v["d1"] / 100) * (1 - v["d2"] / 100)
            return [.money("You pay", after, primary: true), .money("You save", v["price"] - after),
                    .value("Total discount", (1 - after / max(v["price"], 0.000001)) * 100, "%", decimals: 2)]
        },
        Calculator("vat", "VAT", symbol: "building.columns",
                   fields: [.number("amount", "Amount", unit: "€", 100),
                            .choice("rate", "Rate", [CalcChoice("20% (Austria standard)", 20), CalcChoice("13% (Austria reduced)", 13),
                                                     CalcChoice("10% (Austria reduced)", 10), CalcChoice("19% (Germany)", 19),
                                                     CalcChoice("7% (Germany reduced)", 7), CalcChoice("8.1% (Switzerland)", 8.1)], 20),
                            .choice("dir", "Amount is", [CalcChoice("Net (add VAT)", 0), CalcChoice("Gross (remove VAT)", 1)])]) { v in
            let r = v["rate"] / 100
            let net = v.flag("dir") ? v["amount"] / (1 + r) : v["amount"]
            return [.money("Gross", net * (1 + r), primary: !v.flag("dir")), .money("Net", net, primary: v.flag("dir")), .money("VAT", net * r)]
        },
        Calculator("tip", "Tip", symbol: "hand.thumbsup",
                   fields: [.number("bill", "Bill", unit: "€", 46.8), .number("tip", "Tip", unit: "%", 10)]) { v in
            let t = v["bill"] * v["tip"] / 100
            return [.money("Total", v["bill"] + t, primary: true), .money("Tip", t),
                    .money("Rounded up total", (v["bill"] + t).rounded(.up))]
        },
    ])

    static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? abs(a) : gcd(b, a % b) }
}
