import SwiftUI
import NexCore
import NexUI

/// Developer › Unicode and ASCII: browse and search characters, inspect a string character by character.
public enum UnicodeTool {
    public static let id = "developer.unicode"
    public static let info = ToolInfo(
        id: id, title: "Unicode and ASCII Table",
        subtitle: "Browse and search characters, copy as U+ code, HTML, Swift or JS escape; inspect any text",
        symbol: "character.textbox", category: .developer,
        keywords: ["ascii", "unicode", "character", "code point", "utf-8", "utf-16", "emoji", "symbol", "html entity",
                   "escape", "invisible character", "inspect text", "character map", "glyph"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { UnicodeView() } }
}

struct UnicodeView: View {
    enum Mode: String, CaseIterable, Identifiable { case inspect = "Inspect", browse = "Browse", search = "Search"; var id: String { rawValue } }
    @State private var mode: Mode = DemoMode.isActive ? .inspect : .browse
    @State private var text = DemoMode.isActive ? "Café ☕︎ é\u{200B}x" : ""
    @State private var block = UnicodeBlock.common[0]
    @State private var query = ""
    @State private var results: [ScalarInfo] = []
    @State private var selected: ScalarInfo?

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            switch mode {
            case .inspect: TextInputEditor(text: $text, placeholder: "Text to inspect", monospaced: false, minHeight: 90)
            case .browse:
                Picker("Block", selection: $block) { ForEach(UnicodeBlock.common) { Text($0.name).tag($0) } }
            case .search:
                TextField("Name, U+code or character, e.g. arrow right", text: $query)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        } result: {
            switch mode {
            case .inspect: inspectList
            case .browse: grid(block.scalars.map(ScalarInfo.init))
            case .search:
                if query.isEmpty { HintText("Search over 40,000 character names.") }
                else if results.isEmpty { HintText("No characters found.") }
                else { grid(results) }
            }
        }
        .task(id: query) {
            guard mode == .search else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let q = query
            results = await Task.detached(priority: .userInitiated) { UnicodeSearch.search(q) }.value
        }
        .sheet(item: $selected) { info in ScalarDetailSheet(info: info) }
    }

    @ViewBuilder private var inspectList: some View {
        let scalars = Array(text.unicodeScalars.prefix(500))
        if scalars.isEmpty { HintText("Paste text to see every character, including invisible ones.") }
        else {
            Text("\(text.count) characters (graphemes) · \(text.unicodeScalars.count) code points · \(text.utf16.count) UTF-16 units · \(text.utf8.count) UTF-8 bytes")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(scalars.enumerated()), id: \.offset) { _, s in
                let info = ScalarInfo(scalar: s)
                Button { selected = info } label: {
                    HStack(spacing: 12) {
                        Text(info.display).font(.title3).frame(width: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.name).font(.caption.weight(.medium)).lineLimit(1)
                            Text("\(info.codePoint) · \(info.category)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if info.category == "Invisible format character" || info.category == "Control character" {
                            Image(systemName: "eye.slash").foregroundStyle(.orange).accessibilityLabel("Invisible")
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func grid(_ items: [ScalarInfo]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 6)], spacing: 6) {
            ForEach(items) { info in
                Button { selected = info } label: {
                    VStack(spacing: 2) {
                        Text(info.display).font(.title3).frame(height: 30)
                        Text(String(format: "%04X", info.scalar.value)).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(info.name)
            }
        }
    }
}

struct ScalarDetailSheet: View {
    let info: ScalarInfo
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(info.display).font(.system(size: 72)).frame(maxWidth: .infinity).padding(.vertical, 8)
                    Text(info.name).font(.headline).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                    Text(info.category).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                Section("Copy as") {
                    ValueRow("Character", String(info.scalar))
                    ValueRow("Code point", info.codePoint)
                    ValueRow("HTML entity", info.htmlEntity)
                    ValueRow("Swift", info.swiftEscape)
                    ValueRow("JavaScript", info.jsEscape)
                    ValueRow("CSS", info.cssEscape)
                    ValueRow("UTF-8 bytes", info.utf8)
                    ValueRow("UTF-16 units", info.utf16)
                    ValueRow("Decimal", String(info.scalar.value))
                }
            }
            .navigationTitle(info.codePoint)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
