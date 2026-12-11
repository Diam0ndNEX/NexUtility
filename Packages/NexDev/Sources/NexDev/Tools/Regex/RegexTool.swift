import SwiftUI
import NexCore
import NexUI

/// Developer › Regex Tester: live highlighting, groups, replace preview, explanation, library, code.
public enum RegexTool {
    public static let id = "developer.regex"
    public static let info = ToolInfo(
        id: id, title: "Regex Tester",
        subtitle: "Test regular expressions live: matches, groups, replace, plain-English explanation",
        symbol: "text.magnifyingglass", category: .developer,
        keywords: ["regex", "regexp", "regular expression", "pattern", "match", "capture group", "replace", "icu",
                   "javascript", "nsregularexpression", "explain", "cheat sheet"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RegexToolView() } }
}

struct RegexToolView: View {
    enum Tab: String, CaseIterable, Identifiable { case matches = "Matches", replace = "Replace", explain = "Explain", code = "Code"; var id: String { rawValue } }

    @State private var pattern = DemoMode.isActive ? "(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})" : ""
    @State private var text = DemoMode.isActive ? "Releases: 2026-12-10, 2026-12-24 and 2027-01-07." : ""
    @State private var replacement = "$3.$2.$1"
    @AppStorage("dev.regex.flavor") private var flavor: RegexFlavor = .icu
    @State private var flags = RegexFlags()
    @State private var tab: Tab = .matches
    @State private var codeLanguage = "Swift"
    @State private var run: RegexRun?
    @State private var error: String?
    @State private var running = false
    @State private var savingName = ""
    @State private var saving = false
    @State private var showCheatSheet = false
    @State private var stores = LibraryStores.shared

    var body: some View {
        ToolScreen {
            TextField("Pattern", text: $pattern, axis: .vertical)
                .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                .lineLimit(1...4)
                .accessibilityLabel("Regular expression pattern")
            if let error { ErrorText(error) }
            TextInputEditor(text: $text, placeholder: "Test text", minHeight: 120)
        } options: {
            Picker("Engine", selection: $flavor) { ForEach(RegexFlavor.allCases) { Text($0.title).tag($0) } }
            Toggle("Ignore case (i)", isOn: $flags.caseInsensitive)
            Toggle("^ and $ match lines (m)", isOn: $flags.multiline)
            Toggle("Dot matches line breaks (s)", isOn: $flags.dotAll)
            if flavor == .icu { Toggle("Allow comments and spaces (x)", isOn: $flags.extended) }
            Menu {
                Section("Library") {
                    ForEach(RegexLibraryItem.builtIn) { item in
                        Button(item.name) { pattern = item.pattern; if text.isEmpty { text = item.sample } }
                    }
                }
                let saved = stores.presets(for: RegexTool.id)
                if !saved.isEmpty {
                    Section("Saved") {
                        ForEach(saved) { p in
                            Button(p.name) {
                                if let s = LibraryStores.decodeOptions(SavedRegex.self, from: p.optionsJSON) {
                                    pattern = s.pattern; flags = s.flags; flavor = s.flavor; replacement = s.replacement
                                }
                            }
                        }
                    }
                }
            } label: { Label("Patterns", systemImage: "books.vertical") }
            Button { saving = true } label: { Label("Save Pattern", systemImage: "square.and.arrow.down") }
                .disabled(pattern.isEmpty)
            Button { showCheatSheet = true } label: { Label("Cheat Sheet", systemImage: "list.bullet.rectangle") }
        } result: {
            Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            switch tab {
            case .matches: matchesView
            case .replace: replaceView
            case .explain: explainView
            case .code: codeView
            }
        }
        .task(id: RunKey(pattern: pattern, text: text, replacement: replacement, flavor: flavor, flags: flags)) { await evaluate() }
        .alert("Save Pattern", isPresented: $saving) {
            TextField("Name", text: $savingName)
            Button("Save") {
                let item = SavedRegex(pattern: pattern, flags: flags, flavor: flavor, replacement: replacement)
                try? stores.savePreset(item, name: savingName.isEmpty ? pattern : savingName, toolID: RegexTool.id)
                savingName = ""
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showCheatSheet) { RegexCheatSheet { pattern += $0 } }
    }

    struct RunKey: Equatable { var pattern: String, text: String, replacement: String, flavor: RegexFlavor, flags: RegexFlags }

    @ViewBuilder private var matchesView: some View {
        if pattern.isEmpty {
            HintText("Type a pattern. Matches highlight in the text as you type.")
        } else if let run {
            HStack {
                Text(summary(run)).font(.caption).foregroundStyle(run.timedOut ? .orange : .secondary).monospacedDigit()
                Spacer()
                if running { ProgressView().controlSize(.small) }
            }
            Text(highlighted(run))
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(run.matches.prefix(100).enumerated()), id: \.offset) { i, m in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Match \(i + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text("at \(m.range.location)").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Text(substring(m.range)).font(.callout.monospaced()).textSelection(.enabled)
                    ForEach(Array(m.groups.enumerated()), id: \.offset) { gi, g in
                        HStack(alignment: .firstTextBaseline) {
                            Text(m.groupNames[gi].map { "\(gi + 1) \($0)" } ?? "Group \(gi + 1)")
                                .font(.caption.monospaced()).foregroundStyle(groupColor(gi))
                            Text(g.map(substring) ?? "not matched").font(.caption.monospaced())
                                .foregroundStyle(g == nil ? .tertiary : .primary)
                        }
                    }
                }
            }
            if run.matches.count > 100 { Text("Showing 100 of \(run.matches.count) matches.").font(.caption).foregroundStyle(.secondary) }
            if !run.matches.isEmpty { CopyButton(run.matches.map { substring($0.range) }.joined(separator: "\n"), title: "Copy All Matches") }
        }
    }

    @ViewBuilder private var replaceView: some View {
        TextField(flavor == .icu ? "Replace with ($1, ${name})" : "Replace with ($1, $<name>)", text: $replacement)
            .font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
        if let replaced = run?.replaced, !pattern.isEmpty {
            OutputTextView(text: replaced, onUseAsInput: { text = replaced })
        } else {
            HintText("Type a pattern and a replacement to preview the result.")
        }
    }

    @ViewBuilder private var explainView: some View {
        let tokens = RegexExplainer.explain(pattern)
        if tokens.isEmpty { HintText("Type a pattern to see what each part means.") }
        ForEach(Array(tokens.enumerated()), id: \.offset) { _, t in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(t.text).font(.callout.monospaced().weight(.semibold)).foregroundStyle(.tint)
                    .frame(minWidth: 60, alignment: .leading)
                Text(t.meaning).font(.callout)
            }
        }
    }

    @ViewBuilder private var codeView: some View {
        Picker("Language", selection: $codeLanguage) {
            ForEach(["Swift", "JavaScript", "Python"], id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.segmented)
        OutputTextView(text: RegexEngine.snippet(codeLanguage, pattern: pattern, flags: flags), fileName: "regex.txt")
    }

    private func summary(_ run: RegexRun) -> String {
        if run.timedOut { return "Stopped after 2 s: this pattern backtracks too much on this text." }
        let ms = String(format: "%.1f ms", run.duration * 1000)
        return "\(run.matches.count)\(run.truncated ? "+" : "") match\(run.matches.count == 1 ? "" : "es") · \(ms)"
    }

    private func substring(_ r: NSRange) -> String {
        guard let range = Range(r, in: text) else { return "" }
        return String(text[range])
    }

    private func groupColor(_ i: Int) -> Color {
        [Color.orange, .green, .pink, .cyan, .yellow, .purple][i % 6]
    }

    private func highlighted(_ run: RegexRun) -> AttributedString {
        var a = AttributedString(text.count > 20_000 ? String(text.prefix(20_000)) : text)
        let base = String(a.characters)
        for (i, m) in run.matches.prefix(2000).enumerated() {
            if let r = Range(m.range, in: base), let ar = Range(r, in: a) {
                a[ar].backgroundColor = (i % 2 == 0 ? Color.accentColor : Color.purple).opacity(0.35)
            }
            for (gi, g) in m.groups.enumerated() {
                if let g, let r = Range(g, in: base), let ar = Range(r, in: a) {
                    a[ar].underlineStyle = .single
                    a[ar].foregroundColor = groupColor(gi)
                }
            }
        }
        return a
    }

    private func evaluate() async {
        guard !pattern.isEmpty else { run = nil; error = nil; return }
        if let e = RegexEngine.validate(pattern, flavor: flavor, flags: flags) { error = e; run = nil; return }
        error = nil
        running = true
        defer { running = false }
        let p = pattern, t = text, f = flags, fl = flavor, r = replacement
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try await RegexEngine.run(pattern: p, text: t, flavor: fl, flags: f, replacement: r)
            }.value
            if !Task.isCancelled { run = result }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct RegexCheatSheet: View {
    let onInsert: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    struct Item: Hashable { let code: String; let meaning: String }
    struct CheatGroup: Hashable { let title: String; let items: [Item] }

    static let sections: [CheatGroup] = [
        CheatGroup(title: "Characters", items: [Item(code: ".", meaning: "any character"), Item(code: "\\d", meaning: "digit"), Item(code: "\\w", meaning: "word character"), Item(code: "\\s", meaning: "whitespace"),
                        Item(code: "\\D \\W \\S", meaning: "the opposites"), Item(code: "[abc]", meaning: "one of a, b, c"), Item(code: "[^abc]", meaning: "not a, b or c"),
                        Item(code: "[a-z]", meaning: "a to z"), Item(code: "\\p{L}", meaning: "any letter (Unicode)"), Item(code: "\\.", meaning: "a literal dot")]),
        CheatGroup(title: "Anchors", items: [Item(code: "^", meaning: "start of line"), Item(code: "$", meaning: "end of line"), Item(code: "\\b", meaning: "word boundary"), Item(code: "\\A", meaning: "start of text"), Item(code: "\\z", meaning: "end of text")]),
        CheatGroup(title: "Quantifiers", items: [Item(code: "*", meaning: "0 or more"), Item(code: "+", meaning: "1 or more"), Item(code: "?", meaning: "0 or 1"), Item(code: "{3}", meaning: "exactly 3"), Item(code: "{2,5}", meaning: "2 to 5"),
                         Item(code: "{2,}", meaning: "2 or more"), Item(code: "*?", meaning: "lazy: as few as possible")]),
        CheatGroup(title: "Groups", items: [Item(code: "(…)", meaning: "capture group"), Item(code: "(?:…)", meaning: "group without capture"), Item(code: "(?<name>…)", meaning: "named group"),
                    Item(code: "\\1", meaning: "same text as group 1"), Item(code: "a|b", meaning: "a or b")]),
        CheatGroup(title: "Look-around", items: [Item(code: "(?=…)", meaning: "followed by"), Item(code: "(?!…)", meaning: "not followed by"), Item(code: "(?<=…)", meaning: "preceded by"), Item(code: "(?<!…)", meaning: "not preceded by")]),
        CheatGroup(title: "Replace", items: [Item(code: "$1", meaning: "group 1"), Item(code: "${name}", meaning: "named group (ICU)"), Item(code: "$<name>", meaning: "named group (JavaScript)"), Item(code: "$0", meaning: "whole match")]),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(Self.sections, id: \.self) { section in
                    Section(section.title) {
                        ForEach(section.items, id: \.self) { item in
                            Button { onInsert(item.code.components(separatedBy: " ").first ?? item.code); dismiss() } label: {
                                HStack {
                                    Text(item.code).font(.body.monospaced()).foregroundStyle(.tint).frame(width: 110, alignment: .leading)
                                    Text(item.meaning).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Cheat Sheet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
