import SwiftUI
import NexCore
import NexUI

/// Developer › Number Base Converter.
public enum BaseConverterTool {
    public static let id = "developer.base-converter"
    public static let info = ToolInfo(
        id: id, title: "Number Base Converter",
        subtitle: "Binary, octal, decimal, hex and any base 2–36, signed or unsigned, bit view, IEEE 754 floats",
        symbol: "number", category: .developer,
        keywords: ["binary", "hex", "hexadecimal", "octal", "decimal", "radix", "base 36", "two's complement",
                   "bits", "bitwise", "ieee 754", "float", "double", "convert number"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { BaseConverterView() } }
}

struct BaseConverterView: View {
    enum Mode: String, CaseIterable, Identifiable { case integer = "Integer", float = "Float"; var id: String { rawValue } }
    @State private var mode: Mode = .integer
    @State private var input = DemoMode.isActive ? "202" : ""
    @State private var base = 10
    @State private var width: BitWidth = .w32
    @State private var isSigned = false
    @State private var customBase = 36
    @State private var floatInput = DemoMode.isActive ? "0.1" : ""

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if mode == .integer {
                Picker("Input base", selection: $base) {
                    Text("Bin").tag(2); Text("Oct").tag(8); Text("Dec").tag(10); Text("Hex").tag(16); Text("Base \(customBase)").tag(customBase)
                }
                .pickerStyle(.segmented)
                TextField("Number", text: $input).font(.title3.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .keyboardType(base == 10 ? .numbersAndPunctuation : .asciiCapable)
            } else {
                TextField("Decimal number, e.g. 0.1", text: $floatInput).font(.title3.monospaced())
                    .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
            }
        } options: {
            if mode == .integer {
                Picker("Size", selection: $width) { ForEach(BitWidth.allCases) { Text("\($0.rawValue)-bit").tag($0) } }
                Toggle("Signed (two's complement)", isOn: $isSigned)
                Stepper("Custom base: \(customBase)", value: $customBase, in: 2...36)
            }
        } result: {
            if mode == .integer { integerResult } else { floatResult }
        }
    }

    private var bits: Result<UInt64, Error> {
        Result { try BaseConverter.parse(input, base: base, width: width) }
    }

    @ViewBuilder private var integerResult: some View {
        if input.isEmpty {
            HintText("Type a number. Prefixes 0x, 0b and 0o and a minus sign work too.")
        } else {
            switch bits {
            case .failure(let e): ErrorText(e.localizedDescription)
            case .success(let v):
                ValueRow("Decimal", BaseConverter.string(v, base: 10, width: width, signed: isSigned))
                ValueRow("Hex", BaseConverter.string(v, base: 16, width: width, signed: isSigned, grouped: true))
                ValueRow("Octal", BaseConverter.string(v, base: 8, width: width, signed: isSigned))
                ValueRow("Binary", BaseConverter.string(v, base: 2, width: width, signed: isSigned, grouped: true))
                ValueRow("Base \(customBase)", BaseConverter.string(v, base: customBase, width: width, signed: isSigned))
                if !isSigned, BaseConverter.signed(v, width: width) < 0 {
                    LabeledContent("As signed", value: String(BaseConverter.signed(v, width: width))).font(.callout)
                }
                bitGrid(v)
            }
        }
    }

    /// Tap a bit to flip it.
    private func bitGrid(_ v: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Bits (tap to flip)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            let rows = width.rawValue / 16 + (width.rawValue % 16 == 0 ? 0 : 1)
            ForEach(0..<max(rows, 1), id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<min(16, width.rawValue), id: \.self) { col in
                        let bit = width.rawValue - 1 - (row * 16 + col)
                        if bit >= 0 {
                            let on = (v >> UInt64(bit)) & 1 == 1
                            Button {
                                let nv = v ^ (UInt64(1) << UInt64(bit))
                                input = BaseConverter.string(nv, base: base == customBase && ![2, 8, 10, 16].contains(base) ? customBase : base,
                                                             width: width, signed: isSigned && base == 10)
                                Haptics.tap()
                            } label: {
                                Text(on ? "1" : "0")
                                    .font(.caption.monospaced().weight(on ? .bold : .regular))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(on ? AnyShapeStyle(.tint.opacity(0.35)) : AnyShapeStyle(.fill.tertiary), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Bit \(bit), \(on ? "on" : "off")")
                            if col % 4 == 3 && col < 15 { Spacer().frame(width: 3) }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var floatResult: some View {
        let t = floatInput.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { HintText("Type a decimal number to see how Float and Double store it.") }
        else if let d = Double(t) {
            floatSection("Double (64-bit)", BaseConverter.float64(d))
            floatSection("Float (32-bit)", BaseConverter.float32(Float(d)))
        } else { ErrorText("Type a number like 3.14, -2e-5, inf or nan.") }
    }

    private func floatSection(_ title: String, _ p: BaseConverter.FloatParts) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            ValueRow("Stored value", p.exactValue)
            ValueRow("Hex", p.hex)
            HStack(spacing: 4) {
                bitsBlock(String(p.sign), .red, "sign")
                bitsBlock(pad(String(p.exponent, radix: 2), p.exponentBits), .orange, "exponent \(p.unbiasedExponent)")
                bitsBlock(pad(String(p.mantissa, radix: 2), p.mantissaBits), .blue, "mantissa")
            }
            Text(p.kind).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func pad(_ s: String, _ n: Int) -> String { String(repeating: "0", count: max(0, n - s.count)) + s }

    private func bitsBlock(_ bits: String, _ color: Color, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(bits).font(.system(size: 9, design: .monospaced)).foregroundStyle(color).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
