import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Developer › JSON Tool: format, validate, tree and table views, JSONPath, convert, Swift Codable, compare.
public enum JSONTool {
    public static let id = "developer.json"
    public static let info = ToolInfo(
        id: id, title: "JSON Tool",
        subtitle: "Format, validate, browse as a tree, query, convert to YAML, XML, CSV or plist, make Swift structs",
        symbol: "curlybraces.square", category: .developer,
        keywords: ["json", "format", "pretty print", "beautify", "minify", "validate", "lint", "json5", "jsonc",
                   "tree", "jsonpath", "query", "yaml", "xml", "csv", "plist", "property list", "convert", "codable",
                   "swift struct", "sort keys", "compare json", "json diff"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { JSONToolView() } }

    static let sample = """
    {
      "name": "NexUtility",
      "version": 1.2,
      "tags": ["tools", "ios", "ipad"],
      "owner": { "city": "Vienna", "devices": 2 },
      "releases": [
        { "id": 1, "date": "2026-12-10", "notes": "First build" },
        { "id": 2, "date": "2026-12-11", "notes": null }
      ]
    }
    """
}

struct JSONToolView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case format = "Format", tree = "Tree", table = "Table", query = "Query", convert = "Convert", swift = "Swift", compare = "Compare"
        var id: String { rawValue }
    }
    enum InputFormat: String, CaseIterable, Identifiable {
        case auto, json, yaml, xml, csv, plist
        var id: String { rawValue }
        var title: String { self == .auto ? "Detect" : DataFormat(rawValue: rawValue)!.title }
    }

    @State private var input = DemoMode.isActive ? JSONTool.sample : ""
    @State private var other = ""
    @AppStorage("dev.json.mode") private var mode: Mode = .format
    @AppStorage("dev.json.indent") private var indent: JSONIndent = .two
    @AppStorage("dev.json.sort") private var sortKeys = false
    @AppStorage("dev.json.ascii") private var escapeNonASCII = false
    @AppStorage("dev.json.target") private var target: DataFormat = .yaml
    @State private var inputFormat: InputFormat = .auto
    @State private var query = "$.releases[*].date"
    @State private var rootName = "Root"

    @State private var parsed: JSONParseResult?
    @State private var detected: DataFormat = .json
    @State private var parseError: String?
    @State private var output = ""
    @State private var outputError: String?
    @State private var matches: [JSONPath.Match] = []
    @State private var changes: [JSONChange] = []
    @State private var otherError: String?

    var body: some View {
        ToolScreen {
            TextInputEditor(text: $input, placeholder: "Paste JSON (or YAML, XML, CSV, plist)", minHeight: 160)
            Picker("View", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            statusLine
            if mode == .compare {
                Text("Compare with").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextInputEditor(text: $other, placeholder: "Second JSON document", minHeight: 120)
            }
        } options: {
            Picker("Input format", selection: $inputFormat) { ForEach(InputFormat.allCases) { Text($0.title).tag($0) } }
            switch mode {
            case .format, .compare, .tree, .table:
                Picker("Indent", selection: $indent) { ForEach(JSONIndent.allCases) { Text($0.title).tag($0) } }
                Toggle("Sort keys", isOn: $sortKeys)
                Toggle("Escape non-ASCII (\\u)", isOn: $escapeNonASCII)
            case .query:
                TextField("JSONPath, e.g. $.items[?(@.price < 10)].name", text: $query)
                    .font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                Menu("Examples") {
                    ForEach(["$.*", "$..id", "$.releases[0]", "$.releases[-1:]", "$.releases[?(@.notes)]", "$..[?(@.id > 1)]"], id: \.self) { e in
                        Button(e) { query = e }
                    }
                }
            case .convert:
                Picker("Convert to", selection: $target) { ForEach(DataFormat.allCases) { Text($0.title).tag($0) } }
                Picker("Indent (JSON)", selection: $indent) { ForEach(JSONIndent.allCases) { Text($0.title).tag($0) } }
            case .swift:
                TextField("Root type name", text: $rootName).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        } result: {
            resultView
        }
        .task(id: TaskKey(input: input, other: other, mode: mode, indent: indent, sort: sortKeys, ascii: escapeNonASCII,
                          target: target, format: inputFormat, query: query, root: rootName)) {
            await recompute()
        }
    }

    struct TaskKey: Equatable {
        var input: String, other: String, mode: Mode, indent: JSONIndent, sort: Bool, ascii: Bool
        var target: DataFormat, format: InputFormat, query: String, root: String
    }

    @ViewBuilder private var statusLine: some View {
        if input.isEmpty {
            EmptyView()
        } else if let parseError {
            ErrorText(parseError)
        } else if let parsed {
            VStack(alignment: .leading, spacing: 4) {
                Label("Valid \(detected.title)\(parsed.usedExtensions ? " (JSON5 / comments)" : "") · \(parsed.value.typeName) · \(parsed.value.nodeCount) values · depth \(parsed.value.depth)",
                      systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green).font(.callout)
                if !parsed.duplicateKeys.isEmpty {
                    Label("Duplicate keys: \(parsed.duplicateKeys.prefix(5).joined(separator: ", "))\(parsed.duplicateKeys.count > 5 ? "…" : "")",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.caption)
                }
            }
        }
    }

    @ViewBuilder private var resultView: some View {
        if input.isEmpty {
            HintText("Paste or open a document. It's checked as you type.")
            Button("Load Sample") { input = JSONTool.sample }.buttonStyle(.borderless)
        } else if let parsed, parseError == nil {
            switch mode {
            case .format, .convert, .swift:
                if let outputError { ErrorText(outputError) }
                OutputTextView(text: output, fileName: fileName, onUseAsInput: mode == .format ? { input = output } : nil)
            case .tree:
                JSONTreeView(value: sortKeys ? parsed.value.sortedKeys() : parsed.value)
            case .table:
                JSONTableView(value: parsed.value)
            case .query:
                if let outputError { ErrorText(outputError) }
                else {
                    Text("\(matches.count) match\(matches.count == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(matches.prefix(200).enumerated()), id: \.offset) { _, m in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(JSONDiff.short(m.value)).font(.callout.monospaced()).textSelection(.enabled).lineLimit(4)
                        }
                    }
                    if !matches.isEmpty { CopyButton(output, title: "Copy Results as JSON") }
                }
            case .compare:
                if let otherError { ErrorText(otherError) }
                else if other.isEmpty { HintText("Paste a second document to compare. Key order is ignored.") }
                else if changes.isEmpty { Label("The documents are the same (ignoring key order).", systemImage: "equal.circle.fill").foregroundStyle(.green) }
                else {
                    Text("\(changes.count) difference\(changes.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(changes.prefix(500).enumerated()), id: \.offset) { _, c in JSONChangeRow(change: c) }
                    CopyButton(changeReport, title: "Copy Report")
                }
            }
        }
    }

    private var fileName: String {
        switch mode {
        case .convert: "Converted.\(target.fileExtension)"
        case .swift: "\(rootName).swift"
        default: "Formatted.json"
        }
    }

    private var changeReport: String {
        changes.map { c in
            switch c.kind {
            case .added: "+ \(c.path): \(c.new ?? "")"
            case .removed: "- \(c.path): \(c.old ?? "")"
            case .changed: "~ \(c.path): \(c.old ?? "") → \(c.new ?? "")"
            }
        }.joined(separator: "\n")
    }

    private func recompute() async {
        let text = input
        guard !text.isEmpty else { parsed = nil; parseError = nil; output = ""; return }
        if text.count > 200_000 { try? await Task.sleep(nanoseconds: 300_000_000) }
        if Task.isCancelled { return }
        let fmt: DataFormat = inputFormat == .auto ? JSONConvert.detect(text) : DataFormat(rawValue: inputFormat.rawValue)!
        let mode = self.mode, indent = self.indent, sort = sortKeys, ascii = escapeNonASCII, target = self.target
        let query = self.query, root = rootName.isEmpty ? "Root" : rootName, otherText = other
        struct Out: Sendable {
            var parsed: JSONParseResult?; var parseError: String?; var output = ""; var outputError: String?
            var matches: [JSONPath.Match] = []; var changes: [JSONChange] = []; var otherError: String?
        }
        let result: Out = await Task.detached(priority: .userInitiated) {
            var o = Out()
            do {
                if fmt == .json { o.parsed = try JSONParser.parse(text) }
                else { o.parsed = JSONParseResult(value: try JSONConvert.parse(text, from: fmt), duplicateKeys: [], usedExtensions: false) }
            } catch {
                o.parseError = error.localizedDescription
                return o
            }
            guard var v = o.parsed?.value else { return o }
            if sort { v = v.sortedKeys() }
            do {
                switch mode {
                case .format: o.output = JSONWriter.write(v, indent: indent, escapeNonASCII: ascii)
                case .convert: o.output = try JSONConvert.string(v, as: target, indent: indent)
                case .swift: o.output = SwiftCodableGenerator.generate(v, rootName: root)
                case .query:
                    o.matches = try JSONPath.query(query, in: v)
                    o.output = JSONWriter.write(.array(o.matches.map(\.value)), indent: .two)
                case .compare:
                    if !otherText.isEmpty {
                        do {
                            let b = try JSONConvert.parse(otherText, from: JSONConvert.detect(otherText))
                            o.changes = JSONDiff.compare(v, b)
                        } catch { o.otherError = "Second document: \(error.localizedDescription)" }
                    }
                case .tree, .table: break
                }
            } catch {
                o.outputError = error.localizedDescription
            }
            return o
        }.value
        if Task.isCancelled { return }
        detected = fmt
        parsed = result.parsed; parseError = result.parseError; output = result.output; outputError = result.outputError
        matches = result.matches; changes = result.changes; otherError = result.otherError
    }
}

struct JSONChangeRow: View {
    let change: JSONChange
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(change.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                if let old = change.old { Text(old).font(.callout.monospaced()).foregroundStyle(change.kind == .changed ? .red : .primary).strikethrough(change.kind == .changed) }
                if let new = change.new { Text(new).font(.callout.monospaced()).foregroundStyle(change.kind == .changed ? .green : .primary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
    private var icon: String {
        switch change.kind {
        case .added: "plus.circle.fill"
        case .removed: "minus.circle.fill"
        case .changed: "arrow.triangle.2.circlepath.circle.fill"
        }
    }
    private var color: Color {
        switch change.kind {
        case .added: .green
        case .removed: .red
        case .changed: .orange
        }
    }
}

/// Collapsible tree. Children are only built when a node is opened, so big documents stay fast.
struct JSONTreeView: View {
    let value: JSONValue
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            JSONNodeRow(label: "$", path: "$", value: value, level: 0, startExpanded: true)
        }
    }
}

struct JSONNodeRow: View {
    let label: String
    let path: String
    let value: JSONValue
    let level: Int
    var startExpanded = false
    @State private var expanded: Bool?
    @State private var limit = 100

    private var isOpen: Bool { expanded ?? startExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if value.isContainer {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0)).foregroundStyle(.secondary).frame(width: 12)
                } else {
                    Spacer().frame(width: 12)
                }
                Text(label).font(.callout.monospaced().weight(.medium)).foregroundStyle(.tint)
                Text(preview).font(.callout.monospaced()).foregroundStyle(valueColor).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(min(level, 12)) * 14)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture { if value.isContainer { withAnimation(.snappy(duration: 0.2)) { expanded = !isOpen } } }
            .contextMenu {
                Button { Clipboard.copy(path) } label: { Label("Copy Path", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                Button { Clipboard.copy(JSONWriter.write(value)) } label: { Label("Copy Value", systemImage: "doc.on.doc") }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(value.isContainer ? (isOpen ? "Collapse" : "Expand") : "")
            if isOpen {
                let kids = value.children
                ForEach(Array(kids.prefix(limit).enumerated()), id: \.offset) { _, c in
                    JSONNodeRow(label: c.label, path: childPath(c.label), value: c.value, level: level + 1)
                }
                if kids.count > limit {
                    Button("Show \(min(100, kids.count - limit)) more of \(kids.count - limit)") { limit += 100 }
                        .font(.caption).buttonStyle(.borderless)
                        .padding(.leading, CGFloat(min(level + 1, 12)) * 14 + 18)
                }
            }
        }
    }

    private func childPath(_ label: String) -> String {
        label.hasPrefix("[") ? path + label : path + JSONPath.pathPart(label)
    }

    private var preview: String {
        switch value {
        case .object(let o): return "{\(o.count)}"
        case .array(let a): return "[\(a.count)]"
        case .string(let s): return "\"\(s)\""
        default: return JSONWriter.write(value)
        }
    }

    private var valueColor: Color {
        switch value {
        case .string: return .green
        case .number: return .orange
        case .bool: return .purple
        case .null: return .secondary
        default: return .secondary
        }
    }
}

/// Arrays of objects as a scrollable table (first 500 rows, 30 columns).
struct JSONTableView: View {
    let value: JSONValue

    var body: some View {
        let rows: [JSONValue] = {
            if case .array(let a) = value { return a }
            for c in value.children { if case .array(let a) = c.value { return a } }
            return []
        }()
        var columns: [String] = []
        for r in rows.prefix(500) { for c in r.children where !columns.contains(c.label) { columns.append(c.label) } }
        columns = Array(columns.prefix(30))
        return Group {
            if rows.isEmpty || columns.isEmpty {
                HintText("Table view shows an array of objects. This document has none at the top level.")
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        GridRow {
                            ForEach(columns, id: \.self) { Text($0).font(.caption.weight(.bold)).foregroundStyle(.secondary) }
                        }
                        Divider()
                        ForEach(Array(rows.prefix(500).enumerated()), id: \.offset) { _, r in
                            GridRow {
                                ForEach(columns, id: \.self) { c in
                                    Text(cell(r[c])).font(.caption.monospaced()).lineLimit(2).frame(maxWidth: 220, alignment: .leading)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 460)
                if rows.count > 500 { Text("Showing 500 of \(rows.count) rows.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func cell(_ v: JSONValue?) -> String {
        guard let v else { return "" }
        if case .string(let s) = v { return s }
        if case .null = v { return "null" }
        return JSONDiff.short(v)
    }
}
