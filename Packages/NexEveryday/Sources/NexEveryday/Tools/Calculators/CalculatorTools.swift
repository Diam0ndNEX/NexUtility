import SwiftUI
import NexCore
import NexUI

/// One tool per calculator group. Ids never change.
public enum CalculatorTools {
    @MainActor static func make(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, _ keywords: [String],
                     _ group: CalculatorGroup) -> ToolDescriptor {
        let info = ToolInfo(id: id, title: title, subtitle: subtitle, symbol: symbol, category: .everyday,
                            keywords: keywords + group.calculators.map { $0.title.lowercased() })
        return ToolDescriptor(info) { CalculatorGroupView(toolID: id, group: group) }
    }

    @MainActor public static var descriptors: [ToolDescriptor] {
        [
            make("everyday.health", "Health Calculators", "BMI, calories, body fat, water, ideal weight, heart rate zones, running pace",
                 "heart.text.square", ["health", "bmi", "bmr", "tdee", "calories", "body fat", "water", "fitness", "pace", "heart rate"], .health),
            make("everyday.percent", "Percent and Quick Math", "Percent of, percent change, add or remove %, rule of three, ratios, averages",
                 "percent", ["percent", "percentage", "prozent", "rule of three", "dreisatz", "ratio", "average", "grade"], .percent),
            make("everyday.shopping", "Shopping and Bills", "Split a bill, unit price, discounts, VAT and tips",
                 "cart", ["bill split", "split", "unit price", "grundpreis", "discount", "vat", "mwst", "ust", "tip", "trinkgeld"], .shopping),
            make("everyday.money", "Money Calculators", "Savings and compound interest, savings goal, inflation, salary, ROI, margin, break-even",
                 "banknote", ["finance", "compound interest", "savings", "zinsen", "inflation", "salary", "gehalt", "roi", "cagr", "margin", "markup"], .money),
            make("everyday.engineering", "Electronics Calculators", "Ohm's law, resistors, voltage divider, LED resistor, color code, energy cost, battery, cable drop",
                 "bolt.circle", ["engineering", "electronics", "ohm", "resistor", "led", "voltage", "current", "power", "kwh", "battery", "cable"], .engineering),
            make("everyday.home", "Home and Renovation", "Paint, tiles and flooring, wallpaper, concrete, stairs, heating power",
                 "hammer", ["renovation", "diy", "paint", "tiles", "flooring", "laminate", "wallpaper", "concrete", "stairs", "heating"], .home),
            make("everyday.work", "Work, Travel and Shipping", "Fuel cost and consumption, travel time, overtime, hours, parcel volume weight, pallets",
                 "briefcase", ["fuel", "trip", "consumption", "travel", "overtime", "hours", "shipping", "volume weight", "logistics", "pallet"], .work),
        ]
    }
}

struct CalculatorGroupView: View {
    let toolID: String
    let group: CalculatorGroup
    @AppStorage private var selectedID: String
    @AppStorage private var storedValues: Data
    @State private var values: [String: [String: Double]] = [:]
    @State private var loaded = false

    init(toolID: String, group: CalculatorGroup) {
        self.toolID = toolID
        self.group = group
        _selectedID = AppStorage(wrappedValue: group.calculators.first?.id ?? "", "\(toolID).selected")
        _storedValues = AppStorage(wrappedValue: Data(), "\(toolID).values")
    }

    private var calc: Calculator { group.calculator(selectedID) ?? group.calculators[0] }

    var body: some View {
        ToolScreen {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(group.calculators) { c in
                        Button { selectedID = c.id; Haptics.tap() } label: {
                            Label(c.title, systemImage: c.symbol)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(c.id == calc.id ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(c.id == calc.id ? .isSelected : [])
                    }
                }
            }
            ForEach(calc.fields) { f in fieldView(f) }
        } options: {
            Button { values[calc.id] = nil; save() } label: { Label("Reset to Example Values", systemImage: "arrow.counterclockwise") }
            if !calc.footnote.isEmpty { HintText(calc.footnote) }
        } result: {
            let outputs = calc.run(values[calc.id] ?? [:])
            ForEach(outputs.indices, id: \.self) { i in outputView(outputs[i]) }
            CopyButton(outputs.filter { $0.style != .note && $0.style != .warning }.map { "\($0.label): \($0.text)" }.joined(separator: "\n"),
                       title: "Copy Results")
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let v = try? JSONDecoder().decode([String: [String: Double]].self, from: storedValues) { values = v }
        }
    }

    private func binding(_ f: CalcField) -> Binding<Double> {
        Binding(get: { values[calc.id]?[f.id] ?? f.defaultValue },
                set: { new in
                    var v = values[calc.id] ?? [:]
                    var x = new
                    if let r = f.range { x = min(max(x, r.lowerBound), r.upperBound) }
                    v[f.id] = x
                    values[calc.id] = v
                    save()
                })
    }

    /// Units are written with € in the catalog; show the device's own currency symbol instead.
    private func unitText(_ unit: String) -> String {
        unit.replacingOccurrences(of: "€", with: Locale.current.currencySymbol ?? "€")
    }

    private func save() {
        if let d = try? JSONEncoder().encode(values) { storedValues = d }
    }

    @ViewBuilder private func fieldView(_ f: CalcField) -> some View {
        switch f.kind {
        case .number:
            LabeledContent(f.label) {
                HStack(spacing: 4) {
                    TextField(f.label, value: binding(f), format: .number.precision(.fractionLength(0...6)))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                    if !f.unit.isEmpty { Text(unitText(f.unit)).foregroundStyle(.secondary).font(.callout) }
                }
            }
        case .integer:
            let b = binding(f)
            Stepper(value: b, in: f.range ?? 0...1_000_000, step: 1) {
                LabeledContent(f.label) {
                    HStack(spacing: 4) {
                        TextField(f.label, value: b, format: .number.precision(.fractionLength(0)))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit().frame(maxWidth: 80)
                        if !f.unit.isEmpty { Text(unitText(f.unit)).foregroundStyle(.secondary).font(.callout) }
                    }
                }
            }
        case .choice(let choices):
            Picker(f.label, selection: binding(f)) {
                ForEach(choices, id: \.self) { c in Text(c.title).tag(c.value) }
            }
        case .toggle:
            let b = binding(f)
            Toggle(f.label, isOn: Binding(get: { b.wrappedValue != 0 }, set: { b.wrappedValue = $0 ? 1 : 0 }))
        }
    }

    @ViewBuilder private func outputView(_ o: CalcOutput) -> some View {
        switch o.style {
        case .primary:
            VStack(alignment: .leading, spacing: 2) {
                Text(o.label).font(.caption).foregroundStyle(.secondary)
                Text(o.text).font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(2).textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        case .normal:
            ValueRow(o.label, o.text)
        case .note:
            HintText(o.text)
        case .warning:
            Label(o.text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        }
    }
}
