import SwiftUI
import NexCore
import NexUI

/// Developer › UUID and Random: UUID v4/v7, ULID, Nano ID, random strings and numbers, inspector.
public enum IdentifierTool {
    public static let id = "developer.uuid"
    public static let info = ToolInfo(
        id: id, title: "UUID and Random",
        subtitle: "UUID v4 and v7, ULID, Nano ID, random strings and numbers, in bulk; inspect a UUID",
        symbol: "dice", category: .developer,
        keywords: ["uuid", "guid", "uuid4", "uuid7", "ulid", "nanoid", "random", "random string", "random number",
                   "generator", "token", "identifier", "inspect uuid", "bulk"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { IdentifierView() } }
}

struct IdentifierView: View {
    enum Mode: String, CaseIterable, Identifiable { case generate = "Generate", inspect = "Inspect"; var id: String { rawValue } }
    @State private var mode: Mode = .generate
    @State private var options = GeneratorOptions()
    @State private var values: [String] = []
    @State private var error: String?
    @State private var inspectText = ""

    var body: some View {
        ToolScreen(runTitle: "Generate", run: mode == .generate ? { generate() } : nil) {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if mode == .generate {
                Picker("Type", selection: $options.kind) { ForEach(IdentifierKind.allCases) { Text($0.title).tag($0) } }
                Stepper("How many: \(options.count)", value: $options.count, in: 1...IdentifierGenerator.maxCount,
                        step: options.count >= 100 ? 100 : (options.count >= 10 ? 10 : 1))
            } else {
                TextField("UUID or ULID", text: $inspectText).font(.body.monospaced())
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        } options: {
            if mode == .generate {
                switch options.kind {
                case .uuid4, .uuid7:
                    Toggle("Uppercase", isOn: $options.uppercase)
                    Toggle("Hyphens", isOn: $options.hyphens)
                case .ulid:
                    Toggle("Uppercase", isOn: $options.uppercase)
                case .nanoid:
                    Stepper("Length: \(options.length)", value: $options.length, in: 4...64)
                case .randomString:
                    Stepper("Length: \(options.length)", value: $options.length, in: 1...256)
                    Toggle("A–Z", isOn: $options.useUpper)
                    Toggle("a–z", isOn: $options.useLower)
                    Toggle("0–9", isOn: $options.useDigits)
                    Toggle("Symbols", isOn: $options.useSymbols)
                    Toggle("Skip look-alikes (O 0 I l 1)", isOn: $options.excludeLookAlikes)
                    TextField("Custom characters (overrides the above)", text: $options.customAlphabet)
                        .font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                case .randomNumber:
                    HStack {
                        Text("From")
                        TextField("Min", value: $options.minValue, format: .number).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                        Text("to")
                        TextField("Max", value: $options.maxValue, format: .number).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                    Toggle("No repeats", isOn: $options.unique)
                }
            }
        } result: {
            if mode == .inspect {
                if inspectText.isEmpty { HintText("Paste a UUID or ULID to see its version, variant and time.") }
                else if let i = IdentifierGenerator.inspect(inspectText) {
                    LabeledContent("Kind", value: i.kind)
                    if let v = i.version { LabeledContent("Version", value: v) }
                    if let v = i.variant { LabeledContent("Variant", value: v) }
                    if let t = i.timestamp {
                        ValueRow("Created", t.formatted(.iso8601))
                        LabeledContent("Local time", value: t.formatted(date: .abbreviated, time: .standard))
                    }
                    ForEach(i.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                } else { ErrorText("This isn't a UUID or ULID.") }
            } else {
                if let error { ErrorText(error) }
                if values.isEmpty && error == nil { HintText("Tap Generate.") }
                if !values.isEmpty {
                    let joined = values.joined(separator: "\n")
                    HStack {
                        Text("\(values.count) value\(values.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    ForEach(Array(values.prefix(200).enumerated()), id: \.offset) { _, v in
                        HStack {
                            Text(v).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.6)
                            Spacer()
                            CopyButton(v).labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                    if values.count > 200 { Text("Showing 200. Copy or share gets all \(values.count).").font(.caption).foregroundStyle(.secondary) }
                    HStack(spacing: 16) {
                        CopyButton(joined, title: "Copy All")
                        ShareLink(item: joined) { Label("Share", systemImage: "square.and.arrow.up") }
                        SaveTextButton(text: joined, fileName: "ids.txt")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .onAppear { if values.isEmpty { generate() } }
        .onChange(of: options) { if options.count <= 1000 { generate() } }
    }

    private func generate() {
        do { values = try IdentifierGenerator.generate(options); error = nil; Haptics.tap() }
        catch { values = []; self.error = error.localizedDescription }
    }
}
