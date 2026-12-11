import SwiftUI
import NexCore
import NexUI

/// Developer › Text Toolkit: stack case, line, clean and replace steps and run them live on the text.
public enum TextToolkitTool {
    public static let id = "developer.text-toolkit"
    public static let info = ToolInfo(
        id: id, title: "Text Toolkit",
        subtitle: "Change case, sort, dedupe, filter, clean and replace, stacked in any order",
        symbol: "textformat", category: .developer,
        keywords: ["case", "uppercase", "lowercase", "title case", "camelcase", "snake_case", "kebab", "sort lines",
                   "remove duplicates", "dedupe", "unique lines", "empty lines", "prefix", "suffix", "number lines",
                   "join", "split", "find and replace", "replace", "clean", "trim", "whitespace", "smart quotes",
                   "emoji", "zero width", "invisible", "line endings", "strip html", "markdown", "reverse"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TextToolkitView() } }
}

struct TextToolkitView: View {
    @State private var input = DemoMode.isActive ? "banana\nApple\ncherry\napple\n  Banana  \ndate" : ""
    @State private var steps: [TextAction] = []
    @State private var output = ""
    @State private var error: String?
    @State private var editor: StepEditor?
    @State private var savingPreset = false
    @State private var presetName = ""
    @State private var stores = LibraryStores.shared

    enum StepEditor: String, Identifiable {
        case keep, drop, prefix, suffix, number, join, split, replace
        var id: String { rawValue }
    }

    var body: some View {
        ToolScreen {
            TextInputEditor(text: $input)
        } options: {
            stepsSection
        } result: {
            if let error { ErrorText(error) }
            if input.isEmpty {
                HintText("Type or paste text, then add steps. They run top to bottom as you type.")
            } else {
                let st = TextStats.compute(output, detectLanguage: false)
                Text("\(st.characters) characters · \(st.words) words · \(st.lines) lines")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                OutputTextView(text: output, onUseAsInput: { input = output; steps = [] })
            }
        }
        .onChange(of: input, initial: true) { recompute() }
        .onChange(of: steps) { recompute() }
        .sheet(item: $editor) { kind in
            StepEditorSheet(kind: kind) { steps.append($0) }
        }
        .alert("Save Steps as Preset", isPresented: $savingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") {
                try? stores.savePreset(steps, name: presetName.isEmpty ? "Steps" : presetName, toolID: TextToolkitTool.id)
                presetName = ""
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var stepsSection: some View {
        if steps.isEmpty {
            Text("No steps yet. The text passes through unchanged.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            HStack {
                Text("\(index + 1)").font(.caption.weight(.bold).monospacedDigit())
                    .frame(width: 22, height: 22).background(.tint.opacity(0.2), in: Circle())
                Text(step.title).lineLimit(2)
                Spacer()
                Button { steps.remove(at: index) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                    .buttonStyle(.borderless).accessibilityLabel("Remove step \(index + 1)")
            }
        }
        .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
        addMenu
        if !steps.isEmpty {
            HStack {
                Button("Save as Preset") { savingPreset = true }
                Spacer()
                Button("Clear Steps", role: .destructive) { steps = [] }
            }
            .buttonStyle(.borderless)
        }
        let presets = stores.presets(for: TextToolkitTool.id)
        if !presets.isEmpty {
            Menu {
                ForEach(presets) { p in
                    Button(p.name) {
                        if let s = LibraryStores.decodeOptions([TextAction].self, from: p.optionsJSON) { steps = s }
                    }
                }
            } label: { Label("Load Preset", systemImage: "tray.and.arrow.down") }
        }
    }

    private var addMenu: some View {
        Menu {
            Menu("Change Case") {
                ForEach(CaseStyle.allCases) { c in Button(c.title) { steps.append(.changeCase(c)) } }
            }
            Menu("Sort Lines") {
                ForEach(LineSort.allCases) { s in
                    Button(s.title) { steps.append(.sortLines(s, descending: false)) }
                }
                Button("Z to A") { steps.append(.sortLines(.alphabetical, descending: true)) }
                Button("Longest first") { steps.append(.sortLines(.length, descending: true)) }
            }
            Menu("Lines") {
                Button("Remove duplicates") { steps.append(.dedupeLines(caseSensitive: true)) }
                Button("Remove duplicates, ignore case") { steps.append(.dedupeLines(caseSensitive: false)) }
                Button("Remove empty lines") { steps.append(.removeEmptyLines) }
                Button("Keep lines matching…") { editor = .keep }
                Button("Drop lines matching…") { editor = .drop }
                Button("Add prefix…") { editor = .prefix }
                Button("Add suffix…") { editor = .suffix }
                Button("Number lines…") { editor = .number }
                Button("Reverse line order") { steps.append(.reverseLines) }
                Button("Join lines…") { editor = .join }
                Button("Split into lines…") { editor = .split }
            }
            Menu("Clean") {
                ForEach(CleanOption.allCases) { o in Button(o.title) { steps.append(.clean(o)) } }
            }
            Button("Find and Replace…") { editor = .replace }
            Button("Reverse text") { steps.append(.reverseText) }
        } label: {
            Label("Add Step", systemImage: "plus.circle.fill").font(.body.weight(.semibold))
        }
    }

    private func recompute() {
        do {
            output = try TextAction.run(steps, on: input)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Collects the parameters of a step that needs them.
struct StepEditorSheet: View {
    let kind: TextToolkitView.StepEditor
    let onAdd: (TextAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var replacement = ""
    @State private var isRegex = false
    @State private var caseSensitive = false
    @State private var wholeWord = false
    @State private var start = 1
    @State private var separator = ". "

    var body: some View {
        NavigationStack {
            Form {
                switch kind {
                case .keep, .drop, .replace:
                    Section {
                        TextField(isRegex ? "Regular expression" : "Text to find", text: $text)
                            .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                        if kind == .replace {
                            TextField(isRegex ? "Replace with ($1 for groups)" : "Replace with", text: $replacement)
                                .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                        }
                    }
                    Section {
                        Toggle("Regular expression", isOn: $isRegex)
                        Toggle("Match case", isOn: $caseSensitive)
                        Toggle("Whole words only", isOn: $wholeWord)
                    }
                    if isRegex, !text.isEmpty, (try? TextPattern(text, isRegex: true).regex()) == nil {
                        ErrorText("This regular expression isn't valid.")
                    }
                case .prefix, .suffix:
                    TextField(kind == .prefix ? "Prefix, e.g. - " : "Suffix, e.g. ,", text: $text)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                case .number:
                    Stepper("Start at \(start)", value: $start, in: 0...1_000_000)
                    TextField("Separator", text: $separator).font(.body.monospaced())
                case .join, .split:
                    TextField(kind == .join ? "Join with, e.g. , " : "Split at, e.g. ,", text: $text)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    HStack(spacing: 8) {
                        Button("Comma") { text = ", " }
                        Button("Tab") { text = "\t" }
                        Button("Space") { text = " " }
                        Button("New line") { text = "\n" }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { if let a = action { onAdd(a); dismiss() } }.disabled(action == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var title: String {
        switch kind {
        case .keep: "Keep Lines"
        case .drop: "Drop Lines"
        case .prefix: "Add Prefix"
        case .suffix: "Add Suffix"
        case .number: "Number Lines"
        case .join: "Join Lines"
        case .split: "Split Into Lines"
        case .replace: "Find and Replace"
        }
    }

    private var action: TextAction? {
        let p = TextPattern(text, isRegex: isRegex, caseSensitive: caseSensitive, wholeWord: wholeWord)
        switch kind {
        case .keep, .drop, .replace:
            guard !text.isEmpty, (try? p.regex()) != nil else { return nil }
            return kind == .keep ? .keepLines(p) : kind == .drop ? .dropLines(p) : .replace(p, with: replacement)
        case .prefix: return text.isEmpty ? nil : .addPrefix(text)
        case .suffix: return text.isEmpty ? nil : .addSuffix(text)
        case .number: return .numberLines(start: start, separator: separator)
        case .join: return .joinLines(text)
        case .split: return text.isEmpty ? nil : .splitLines(text)
        }
    }
}
