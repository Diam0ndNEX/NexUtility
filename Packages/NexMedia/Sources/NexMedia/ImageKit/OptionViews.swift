import SwiftUI
import NexCore
import NexUI

/// Built-in and saved presets for a tool, plus "Save as preset".
public struct PresetMenu<O: Codable & Equatable>: View {
    let toolID: String
    let builtIn: [(String, O)]
    @Binding var options: O
    @Environment(LibraryStores.self) private var stores
    @State private var naming = false
    @State private var name = ""

    public init(toolID: String, builtIn: [(String, O)], options: Binding<O>) {
        self.toolID = toolID; self.builtIn = builtIn; self._options = options
    }

    public var body: some View {
        let saved = stores.presets(for: toolID)
        Menu {
            if !builtIn.isEmpty {
                Section("Presets") {
                    ForEach(builtIn.indices, id: \.self) { i in
                        Button(builtIn[i].0) { options = builtIn[i].1 }
                    }
                }
            }
            if !saved.isEmpty {
                Section("Saved") {
                    ForEach(saved) { p in
                        Button(p.name) {
                            if let o = LibraryStores.decodeOptions(O.self, from: p.optionsJSON) { options = o }
                        }
                    }
                }
                Menu("Delete Saved Preset") {
                    ForEach(saved) { p in Button(p.name, role: .destructive) { stores.presets.delete(id: p.id) } }
                }
            }
            Button("Save Current Settings…", systemImage: "plus") { name = ""; naming = true }
        } label: {
            Label("Presets", systemImage: "slider.horizontal.below.square.and.square.filled")
        }
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { try? stores.savePreset(options, name: n, toolID: toolID) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Editing state for a ResizeSpec (keeps the numbers of every mode while you switch).
public struct ResizeEditor: View {
    public enum Mode: String, CaseIterable, Identifiable {
        case none, longest, width, height, exact, percent, megapixels
        public var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "Original size"
            case .longest: "Longest side"
            case .width: "Width"
            case .height: "Height"
            case .exact: "Exact size"
            case .percent: "Percentage"
            case .megapixels: "Megapixels"
            }
        }
    }

    @Binding var spec: ResizeSpec
    var allowNone = true
    @State private var mode: Mode = .none
    @State private var a = 1600
    @State private var b = 1200
    @State private var fit: FitMode = .fit
    @State private var percent = 50.0
    @State private var mp = 12.0

    public init(spec: Binding<ResizeSpec>, allowNone: Bool = true) { self._spec = spec; self.allowNone = allowNone }

    public var body: some View {
        Picker("Resize", selection: $mode) {
            ForEach(Mode.allCases.filter { allowNone || $0 != .none }) { Text($0.title).tag($0) }
        }
        .onAppear(perform: load)
        .onChange(of: spec) { if built != spec { load() } }
        .onChange(of: mode) { spec = built }
        .onChange(of: a) { spec = built }
        .onChange(of: b) { spec = built }
        .onChange(of: fit) { spec = built }
        .onChange(of: percent) { spec = built }
        .onChange(of: mp) { spec = built }
        switch mode {
        case .none: EmptyView()
        case .longest, .width, .height:
            PixelField(label: "Pixels", value: $a)
        case .exact:
            PixelField(label: "Width", value: $a)
            PixelField(label: "Height", value: $b)
            Picker("Fit", selection: $fit) { ForEach(FitMode.allCases) { Text($0.title).tag($0) } }
        case .percent:
            ValueSlider("Scale", value: $percent, in: 5...400, step: 5) { "\(Int($0))%" }
        case .megapixels:
            ValueSlider("Megapixels", value: $mp, in: 0.5...48, step: 0.5) { String(format: "%.1f MP", $0) }
        }
    }

    private var built: ResizeSpec {
        switch mode {
        case .none: .none
        case .longest: .longestSide(a)
        case .width: .width(a)
        case .height: .height(a)
        case .exact: .exact(width: a, height: b, mode: fit)
        case .percent: .percent(percent)
        case .megapixels: .megapixels(mp)
        }
    }

    private func load() {
        switch spec {
        case .none: mode = allowNone ? .none : .longest
        case .longestSide(let v): mode = .longest; a = v
        case .width(let v): mode = .width; a = v
        case .height(let v): mode = .height; a = v
        case .exact(let w, let h, let m): mode = .exact; a = w; b = h; fit = m
        case .percent(let p): mode = .percent; percent = p
        case .megapixels(let m): mode = .megapixels; mp = m
        }
    }
}

/// An integer field with a "px" suffix.
public struct PixelField: View {
    let label: String
    @Binding var value: Int
    var suffix = "px"
    public init(label: String, value: Binding<Int>, suffix: String = "px") { self.label = label; self._value = value; self.suffix = suffix }
    public var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: $value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
                .monospacedDigit()
            Text(suffix).foregroundStyle(.secondary)
        }
    }
}

/// A titled group of options. ToolScreen already wraps options in a Section, so groups use a header row
/// instead of nested Sections.
public struct OptionGroup<Content: View>: View {
    let title: String
    let content: Content
    public init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    public var body: some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
        content
    }
}
