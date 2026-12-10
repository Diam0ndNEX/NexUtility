import SwiftUI
import NexCore
import NexUI

/// Developer › Diff: compare two texts or files side by side or inline, export or apply a unified patch.
public enum DiffTool {
    public static let id = "developer.diff"
    public static let info = ToolInfo(
        id: id, title: "Text Diff",
        subtitle: "Compare two texts or files, word-level highlights, export or apply a patch",
        symbol: "plusminus.circle", category: .developer,
        keywords: ["diff", "compare", "difference", "changes", "patch", "unified diff", "merge", "side by side", "text compare"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DiffToolView() } }
}

struct DiffToolView: View {
    enum Mode: String, CaseIterable, Identifiable { case compare = "Compare", apply = "Apply Patch"; var id: String { rawValue } }
    enum Layout: String, CaseIterable, Identifiable { case inline = "Inline", sideBySide = "Side by Side", patch = "Patch"; var id: String { rawValue } }

    @State private var left = DemoMode.isActive ? "name: NexUtility\nversion: 1.0\ncolor: cyan\nowner: Marvi\n" : ""
    @State private var right = DemoMode.isActive ? "name: NexUtility\nversion: 1.1\ncolor: violet\nowner: Marvi\nicon: dark\n" : ""
    @State private var mode: Mode = .compare
    @AppStorage("dev.diff.layout") private var layout: Layout = .inline
    @State private var options = DiffOptions()
    @State private var result: DiffResult?
    @State private var patched: String?
    @State private var error: String?

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            Text(mode == .compare ? "Original" : "Text to patch").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextInputEditor(text: $left, placeholder: mode == .compare ? "Original text" : "Original text", minHeight: 110)
            Text(mode == .compare ? "Changed" : "Unified diff patch").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextInputEditor(text: $right, placeholder: mode == .compare ? "Changed text" : "--- a\n+++ b\n@@ -1,2 +1,2 @@", minHeight: 110)
            Button { swap(&left, &right) } label: { Label("Swap", systemImage: "arrow.up.arrow.down") }
                .buttonStyle(.borderless).disabled(mode == .apply)
        } options: {
            if mode == .compare {
                Picker("Show", selection: $layout) { ForEach(Layout.allCases) { Text($0.rawValue).tag($0) } }
                Toggle("Ignore whitespace", isOn: $options.ignoreWhitespace)
                Toggle("Ignore case", isOn: $options.ignoreCase)
                Toggle("Ignore line endings", isOn: $options.ignoreLineEndings)
                Toggle("Highlight words (off: characters)", isOn: $options.wordLevel)
            } else {
                Text("Paste a patch made with diff -u or git diff. Each hunk must match the text exactly.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } result: {
            if let error { ErrorText(error) }
            if mode == .apply {
                if let patched { OutputTextView(text: patched, fileName: "Patched.txt", onUseAsInput: { left = patched; right = "" }) }
                else if error == nil { HintText("Paste the original text and a patch.") }
            } else if left.isEmpty && right.isEmpty {
                HintText("Paste or open two texts to compare them.")
            } else if let result {
                summary(result)
                if !result.identical {
                    switch layout {
                    case .inline: InlineDiffView(result: result, options: options)
                    case .sideBySide: SideBySideDiffView(result: result, options: options)
                    case .patch:
                        OutputTextView(text: DiffEngine.unified(result, leftName: "original", rightName: "changed"), fileName: "changes.diff")
                    }
                }
            }
        }
        .task(id: Key(left: left, right: right, options: options, mode: mode)) { await recompute() }
    }

    struct Key: Equatable { var left: String, right: String, options: DiffOptions, mode: Mode }

    @ViewBuilder private func summary(_ r: DiffResult) -> some View {
        if r.identical {
            Label("No differences\(options.ignoreWhitespace || options.ignoreCase ? " (with the ignore options)" : "").", systemImage: "equal.circle.fill")
                .foregroundStyle(.green)
        } else {
            HStack(spacing: 14) {
                Label("\(r.added) added", systemImage: "plus").foregroundStyle(.green)
                Label("\(r.removed) removed", systemImage: "minus").foregroundStyle(.red)
                Spacer()
                ShareLink(item: DiffEngine.unified(r, leftName: "original", rightName: "changed")) {
                    Label("Patch", systemImage: "square.and.arrow.up")
                }
            }
            .font(.callout.weight(.medium)).labelStyle(.titleAndIcon).buttonStyle(.borderless)
        }
    }

    private func recompute() async {
        error = nil
        let l = left, r = right, o = options
        if mode == .apply {
            result = nil
            guard !l.isEmpty, !r.isEmpty else { patched = nil; return }
            do { patched = try DiffEngine.applyPatch(r, to: l) } catch { patched = nil; self.error = error.localizedDescription }
            return
        }
        patched = nil
        if l.count + r.count > 200_000 { try? await Task.sleep(nanoseconds: 300_000_000) }
        if Task.isCancelled { return }
        let res = await Task.detached(priority: .userInitiated) { DiffEngine.diff(l, r, options: o) }.value
        if !Task.isCancelled { result = res }
    }
}

private let addedBG = Color.green.opacity(0.18)
private let removedBG = Color.red.opacity(0.18)
private let rowLimit = 3000

struct InlineDiffView: View {
    let result: DiffResult
    let options: DiffOptions

    var body: some View {
        let rows = result.rows
        ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.prefix(rowLimit).enumerated()), id: \.offset) { _, row in
                    switch row.kind {
                    case .same: line(" ", result.left[row.left!], bg: .clear, number: row.left! + 1)
                    case .removed: line("-", result.left[row.left!], bg: removedBG, number: row.left! + 1)
                    case .added: line("+", result.right[row.right!], bg: addedBG, number: row.right! + 1)
                    case .changed:
                        let segs = DiffEngine.inline(result.left[row.left!], result.right[row.right!], wordLevel: options.wordLevel)
                        segmentLine("-", segs.left, bg: removedBG, highlight: .red, number: row.left! + 1)
                        segmentLine("+", segs.right, bg: addedBG, highlight: .green, number: row.right! + 1)
                    }
                }
            }
            .font(.caption.monospaced())
        }
        .frame(maxHeight: 520)
        if rows.count > rowLimit { Text("Showing the first \(rowLimit) lines.").font(.caption).foregroundStyle(.secondary) }
    }

    private func line(_ mark: String, _ text: String, bg: Color, number: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(number)").foregroundStyle(.tertiary).frame(minWidth: 30, alignment: .trailing)
            Text(mark).foregroundStyle(.secondary)
            Text(text.isEmpty ? " " : text).fixedSize()
        }
        .padding(.vertical, 1).padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
    }

    private func segmentLine(_ mark: String, _ segs: [InlineSegment], bg: Color, highlight: Color, number: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(number)").foregroundStyle(.tertiary).frame(minWidth: 30, alignment: .trailing)
            Text(mark).foregroundStyle(.secondary)
            Text(InlineDiffView.attributed(segs, highlight: highlight)).fixedSize()
        }
        .padding(.vertical, 1).padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
    }

    static func attributed(_ segs: [InlineSegment], highlight: Color) -> AttributedString {
        var out = AttributedString()
        for s in segs {
            var part = AttributedString(s.text)
            if s.changed { part.backgroundColor = highlight.opacity(0.45) }
            out += part
        }
        return out
    }
}

struct SideBySideDiffView: View {
    let result: DiffResult
    let options: DiffOptions

    var body: some View {
        let rows = result.rows
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.prefix(rowLimit).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 0) {
                        cell(row, left: true)
                        Divider()
                        cell(row, left: false)
                    }
                }
            }
            .font(.caption2.monospaced())
        }
        .frame(maxHeight: 520)
    }

    @ViewBuilder private func cell(_ row: DiffRow, left: Bool) -> some View {
        let idx = left ? row.left : row.right
        let lines = left ? result.left : result.right
        let bg: Color = {
            switch row.kind {
            case .same: return .clear
            case .removed: return left ? removedBG : Color.gray.opacity(0.08)
            case .added: return left ? Color.gray.opacity(0.08) : addedBG
            case .changed: return left ? removedBG : addedBG
            }
        }()
        HStack(alignment: .top, spacing: 4) {
            Text(idx.map { "\($0 + 1)" } ?? "").foregroundStyle(.tertiary).frame(minWidth: 26, alignment: .trailing)
            if let idx {
                if row.kind == .changed, let l = row.left, let r = row.right {
                    let segs = DiffEngine.inline(result.left[l], result.right[r], wordLevel: options.wordLevel)
                    Text(InlineDiffView.attributed(left ? segs.left : segs.right, highlight: left ? .red : .green))
                } else {
                    Text(lines[idx].isEmpty ? " " : lines[idx])
                }
            } else {
                Text(" ")
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
    }
}
