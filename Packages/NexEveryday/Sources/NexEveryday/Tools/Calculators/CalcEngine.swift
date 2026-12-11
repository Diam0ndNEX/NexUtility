import Foundation

public struct CalcChoice: Sendable, Hashable {
    public let title: String
    public let value: Double
    public init(_ title: String, _ value: Double) { self.title = title; self.value = value }
}

public struct CalcField: Sendable, Identifiable {
    public enum Kind: Sendable { case number, integer, choice([CalcChoice]), toggle }
    public let id: String
    public let label: String
    public let unit: String
    public let defaultValue: Double
    public let kind: Kind
    public let range: ClosedRange<Double>?

    public static func number(_ id: String, _ label: String, unit: String = "", _ value: Double, range: ClosedRange<Double>? = nil) -> CalcField {
        CalcField(id: id, label: label, unit: unit, defaultValue: value, kind: .number, range: range)
    }
    public static func integer(_ id: String, _ label: String, unit: String = "", _ value: Double, range: ClosedRange<Double>? = nil) -> CalcField {
        CalcField(id: id, label: label, unit: unit, defaultValue: value, kind: .integer, range: range)
    }
    public static func choice(_ id: String, _ label: String, _ choices: [CalcChoice], _ value: Double? = nil) -> CalcField {
        CalcField(id: id, label: label, unit: "", defaultValue: value ?? choices.first?.value ?? 0, kind: .choice(choices), range: nil)
    }
    public static func toggle(_ id: String, _ label: String, _ on: Bool = false) -> CalcField {
        CalcField(id: id, label: label, unit: "", defaultValue: on ? 1 : 0, kind: .toggle, range: nil)
    }
}

public struct CalcOutput: Sendable, Hashable {
    public enum Style: Sendable, Hashable { case primary, normal, note, warning }
    public let label: String
    public let text: String
    public let style: Style

    public init(_ label: String, _ text: String, style: Style = .normal) { self.label = label; self.text = text; self.style = style }

    public static func value(_ label: String, _ v: Double, _ unit: String = "", decimals: Int = 2, primary: Bool = false) -> CalcOutput {
        CalcOutput(label, CalcFormat.number(v, decimals: decimals) + (unit.isEmpty ? "" : " " + unit), style: primary ? .primary : .normal)
    }
    public static func money(_ label: String, _ v: Double, primary: Bool = false) -> CalcOutput {
        CalcOutput(label, CalcFormat.money(v), style: primary ? .primary : .normal)
    }
    public static func note(_ text: String) -> CalcOutput { CalcOutput("", text, style: .note) }
    public static func warning(_ text: String) -> CalcOutput { CalcOutput("", text, style: .warning) }
}

/// Values by field id. Missing ids read as 0.
public struct CalcValues: Sendable {
    public var values: [String: Double]
    public init(_ values: [String: Double]) { self.values = values }
    public subscript(_ id: String) -> Double { values[id] ?? 0 }
    public func flag(_ id: String) -> Bool { (values[id] ?? 0) != 0 }
}

public struct Calculator: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let symbol: String
    public let fields: [CalcField]
    public let footnote: String
    public let compute: @Sendable (CalcValues) -> [CalcOutput]

    public init(_ id: String, _ title: String, symbol: String, footnote: String = "", fields: [CalcField],
                compute: @escaping @Sendable (CalcValues) -> [CalcOutput]) {
        self.id = id; self.title = title; self.symbol = symbol; self.fields = fields; self.footnote = footnote; self.compute = compute
    }

    public var defaults: [String: Double] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.defaultValue) })
    }

    /// Runs with defaults filled in for anything missing; non-finite numbers become a dash.
    public func run(_ values: [String: Double]) -> [CalcOutput] {
        compute(CalcValues(defaults.merging(values) { _, new in new }))
    }
}

public enum CalcFormat {
    public static func number(_ v: Double, decimals: Int = 2) -> String {
        guard v.isFinite else { return "–" }
        return v.formatted(.number.precision(.fractionLength(0...decimals)))
    }
    public static func money(_ v: Double) -> String {
        guard v.isFinite else { return "–" }
        return v.formatted(.currency(code: Locale.current.currency?.identifier ?? "EUR"))
    }
    public static func duration(hours h: Double) -> String {
        guard h.isFinite, h >= 0 else { return "–" }
        let total = Int((h * 60).rounded())
        let d = total / 1440, hh = (total % 1440) / 60, m = total % 60
        if d > 0 { return "\(d) d \(hh) h \(m) min" }
        return hh > 0 ? "\(hh) h \(m) min" : "\(m) min"
    }
    public static func pace(minutesPerKm: Double) -> String {
        guard minutesPerKm.isFinite, minutesPerKm > 0 else { return "–" }
        let s = Int((minutesPerKm * 60).rounded())
        return String(format: "%d:%02d /km", s / 60, s % 60)
    }
}

/// A group of calculators shown as one tool.
public struct CalculatorGroup: Sendable {
    public let calculators: [Calculator]
    public func calculator(_ id: String) -> Calculator? { calculators.first { $0.id == id } }
}
