import SwiftUI
import NexCore
import NexUI

public struct SequenceOptions: Codable, Hashable, Sendable {
    public var start: Double = 1
    public var step: Double = 1
    public var count = 20
    public var padding = 0
    public var decimals = 0
    public var prefix = ""
    public var suffix = ""
    public var separator = "\n"
    public var random = false
    public var randomMin = 1
    public var randomMax = 100
    public init() {}
}

public enum NumberSequence {
    public static let maxCount = 100_000

    public static func generate(_ o: SequenceOptions) throws -> [String] {
        let n = min(max(o.count, 1), maxCount)
        if o.random {
            guard o.randomMin <= o.randomMax else { throw CodecError("The minimum must not be larger than the maximum.") }
            let span = o.randomMax - o.randomMin + 1
            guard n <= span else { throw CodecError("Only \(span) different numbers fit between \(o.randomMin) and \(o.randomMax).") }
            let values: [Int]
            if span <= 1_000_000 { values = Array((o.randomMin...o.randomMax).shuffled().prefix(n)) }
            else {
                var seen = Set<Int>()
                var v: [Int] = []
                while v.count < n { let x = Int.random(in: o.randomMin...o.randomMax); if seen.insert(x).inserted { v.append(x) } }
                values = v
            }
            return values.map { format(Double($0), o, decimals: 0) }
        }
        return (0..<n).map { format(o.start + Double($0) * o.step, o, decimals: o.decimals) }
    }

    static func format(_ v: Double, _ o: SequenceOptions, decimals: Int) -> String {
        var s = decimals > 0 ? String(format: "%.\(decimals)f", v) : String(Int64(v.rounded()))
        if o.padding > 0 {
            let negative = s.hasPrefix("-")
            if negative { s.removeFirst() }
            let intPart = s.split(separator: ".", maxSplits: 1).first.map(String.init) ?? s
            if intPart.count < o.padding { s = String(repeating: "0", count: o.padding - intPart.count) + s }
            if negative { s = "-" + s }
        }
        return o.prefix + s + o.suffix
    }
}

/// Developer › Number Sequence Generator.
public enum NumberSequenceTool {
    public static let id = "developer.number-sequence"
    public static let info = ToolInfo(
        id: id, title: "Number Sequence Generator",
        subtitle: "Numbered lists with start, step, zero padding, prefix and suffix, or random numbers without repeats",
        symbol: "list.number", category: .developer,
        keywords: ["sequence", "numbers", "number list", "batch numbers", "serial", "padding", "leading zeros", "lottery", "random without repeats", "series"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { NumberSequenceView() } }
}

struct NumberSequenceView: View {
    @State private var o: SequenceOptions = {
        var o = SequenceOptions()
        if DemoMode.isActive { o.prefix = "INV-2026-"; o.padding = 4; o.count = 12 }
        return o
    }()

    var body: some View {
        ToolScreen {
            Picker("Kind", selection: $o.random) { Text("Sequence").tag(false); Text("Random, no repeats").tag(true) }
                .pickerStyle(.segmented)
            Stepper("How many: \(o.count)", value: $o.count, in: 1...NumberSequence.maxCount,
                    step: o.count >= 1000 ? 1000 : (o.count >= 100 ? 100 : (o.count >= 10 ? 10 : 1)))
            if o.random {
                numberRow("From", value: Binding(get: { Double(o.randomMin) }, set: { o.randomMin = Int($0) }))
                numberRow("To", value: Binding(get: { Double(o.randomMax) }, set: { o.randomMax = Int($0) }))
            } else {
                numberRow("Start", value: $o.start)
                numberRow("Step", value: $o.step)
            }
        } options: {
            Stepper("Zero padding: \(o.padding == 0 ? "off" : "\(o.padding) digits")", value: $o.padding, in: 0...12)
            if !o.random { Stepper("Decimals: \(o.decimals)", value: $o.decimals, in: 0...6) }
            TextField("Prefix", text: $o.prefix).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Suffix", text: $o.suffix).autocorrectionDisabled().textInputAutocapitalization(.never)
            Picker("Separator", selection: $o.separator) {
                Text("New line").tag("\n"); Text("Comma").tag(", "); Text("Space").tag(" "); Text("Tab").tag("\t"); Text("Semicolon").tag(";")
            }
        } result: {
            switch Result(catching: { try NumberSequence.generate(o) }) {
            case .failure(let e): ErrorText(e.localizedDescription)
            case .success(let values):
                let text = values.joined(separator: o.separator)
                Text("\(values.count) numbers · \(values.first ?? "") … \(values.last ?? "")").font(.caption).foregroundStyle(.secondary)
                OutputTextView(text: text.count > 200_000 ? String(text.prefix(200_000)) + "…" : text, fileName: "Numbers.txt")
                if text.count > 200_000 { CopyButton(text, title: "Copy All \(values.count)") }
            }
        }
    }

    private func numberRow(_ label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: value, format: .number).keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing).frame(maxWidth: 160)
        }
    }
}
