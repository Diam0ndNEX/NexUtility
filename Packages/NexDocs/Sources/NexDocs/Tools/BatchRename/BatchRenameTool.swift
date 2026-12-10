import SwiftUI
import NexCore
import NexUI

/// Documents › Batch Rename.
public enum BatchRenameTool {
    public static let id = "documents.batch-rename"
    public static let info = ToolInfo(
        id: id,
        title: "Batch Rename",
        subtitle: "Rename many files with a rule stack: replace, regex, numbers, dates, case; live preview and undo",
        symbol: "character.cursor.ibeam",
        category: .documents,
        keywords: ["rename", "batch", "bulk", "files", "regex", "numbering", "sequence", "date taken", "prefix", "suffix",
                   "extension", "lowercase", "photos by date"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { BatchRenameView() } }

    static var presets: [(String, BatchRenameOperation.Options)] {
        // "Photos by Date": IMG_4021.HEIC → 2026-12-10_001.HEIC
        var photos = BatchRenameOperation.Options()
        photos.rules = [.regex(pattern: "^.*$", template: ""),
                        .date(source: .dateTaken, format: "yyyy-MM-dd", atStart: true, separator: ""),
                        .number(start: 1, step: 1, padding: 3, atStart: false, separator: "_")]
        var clean = BatchRenameOperation.Options()
        clean.rules = [.transliterate, .replace(find: "_", with: " ", caseSensitive: false), .trim, .changeCase(.title)]
        return [("Photos by Date", photos), ("Clean Names", clean)]
    }
}

struct BatchRenameView: View {
    @State private var folder: URL?
    @State private var items: [RenameItem] = []
    @State private var existing: Set<String> = []
    @State private var options = BatchRenameOperation.Options()
    @State private var sort: FileSortOrder = .name
    @State private var filter = ""
    @State private var pickingFolder = false
    @State private var lastRecord: BatchRenameOperation.Record?
    @State private var status: String?
    @State private var error: String?

    private var shown: [RenameItem] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let list = f.isEmpty ? items : items.filter { $0.url.lastPathComponent.lowercased().contains(f) || $0.url.pathExtension.lowercased() == f }
        switch sort {
        case .asAdded, .name:
            return list.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        case .dateModified:
            return list.sorted { ($0.taken ?? $0.modified ?? .distantPast) < ($1.taken ?? $1.modified ?? .distantPast) }
        }
    }

    var body: some View {
        let list = shown
        let names = BatchRename.newNames(list, rules: options.rules)
        let clashes = BatchRename.conflicts(list, newNames: names, existing: existing)
        let changes = zip(list, names).filter { $0.0.url.lastPathComponent != $0.1 }.count
        ToolScreen(runTitle: changes == 0 ? "Rename" : "Rename \(changes.counted("File"))", canRun: changes > 0, run: { await rename(list) }) {
            Button { pickingFolder = true } label: {
                Label(folder?.lastPathComponent ?? "Choose Folder", systemImage: "folder")
            }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { r in
                if case .success(let url) = r { load(url) }
            }
            if folder != nil {
                TextField("Only files containing… or an extension (jpg)", text: $filter)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker("Order Before Numbering", selection: $sort) {
                    Text("Name").tag(FileSortOrder.name)
                    Text("Date (taken or modified)").tag(FileSortOrder.dateModified)
                }
            } else {
                Text("Pick a folder in Files. Renaming needs access to the folder, not only the files.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } options: {
            ForEach(Array(options.rules.enumerated()), id: \.offset) { i, _ in
                RenameRuleEditor(rule: $options.rules[i]) { options.rules.remove(at: i) }
            }
            .onMove { options.rules.move(fromOffsets: $0, toOffset: $1) }
            Menu {
                ForEach(RenameRule.templates) { t in Button(t.title) { options.rules.append(t) } }
            } label: { Label("Add Rule", systemImage: "plus.circle") }
            Picker("When Names Clash", selection: $options.collision) {
                ForEach(RenameCollision.allCases) { Text($0.title).tag($0) }
            }
        } result: {
            if let error { ErrorText(error) }
            if let status {
                Label(status, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if lastRecord != nil, let folder {
                    Button { undo(folder) } label: { Label("Undo Rename", systemImage: "arrow.uturn.backward") }
                }
            }
            if !clashes.isEmpty {
                Label("\(clashes.count.counted("name")) clash", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            if list.isEmpty {
                Text(folder == nil ? "Choose a folder to see a live preview." : "No files match.").foregroundStyle(.secondary)
            }
            ForEach(Array(zip(list.indices, list).prefix(300)), id: \.0) { i, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(names[i]).font(.callout.weight(.medium)).lineLimit(1)
                        .foregroundStyle(clashes.contains(i) ? Color.orange : names[i] == item.url.lastPathComponent ? Color.secondary : Color.primary)
                }
            }
            if list.count > 300 { Text("…and \(list.count - 300) more").font(.caption).foregroundStyle(.secondary) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: BatchRenameTool.id, options: $options, builtIn: BatchRenameTool.presets)
            }
        }
        .task {
            if DemoMode.isActive, folder == nil {
                let demo = NexPaths.documents.appendingPathComponent("Sample", isDirectory: true)
                _ = SampleDocs.demoFiles(); _ = DocsDemoImages.make()
                load(demo, scoped: false)
            }
        }
    }

    private func load(_ url: URL, scoped: Bool = true) {
        if scoped { _ = DocsFolder.files(in: url, pdfs: false, images: false) } // keeps folder access open
        folder = url
        status = nil; error = nil; lastRecord = nil
        reload()
    }

    private func reload() {
        guard let folder else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false }
        items = files.map(RenameItem.read)
        existing = Set(urls.map { $0.lastPathComponent.lowercased() })
    }

    private func rename(_ list: [RenameItem]) async {
        guard let folder else { return }
        error = nil; status = nil
        let op = BatchRenameOperation(folder: folder, items: list)
        do {
            let record = try await JobRunner.shared.run(op, options: options, title: folder.lastPathComponent) {
                JobSummary("Renamed \($0.renamed.count.counted("file"))", outputs: Array($0.renamed.values))
            }
            lastRecord = record
            status = "Renamed \(record.renamed.count.counted("file"))"
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
        reload()
    }

    private func undo(_ folder: URL) {
        guard let record = lastRecord else { return }
        do {
            let n = try BatchRenameOperation.undo(record, folder: folder)
            status = "Restored \(n.counted("name"))"
            lastRecord = nil
        } catch {
            self.error = error.localizedDescription
        }
        reload()
    }
}

/// Edits one rule in place.
struct RenameRuleEditor: View {
    @Binding var rule: RenameRule
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(rule.title).font(.subheadline.weight(.semibold))
                Spacer()
                Button(role: .destructive, action: remove) { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(rule.title)")
            }
            fields
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var fields: some View {
        switch rule {
        case .replace(let find, let with, let cs):
            field("Find", find) { rule = .replace(find: $0, with: with, caseSensitive: cs) }
            field("Replace With", with) { rule = .replace(find: find, with: $0, caseSensitive: cs) }
            Toggle("Match Case", isOn: Binding(get: { cs }, set: { rule = .replace(find: find, with: with, caseSensitive: $0) }))
        case .regex(let pattern, let template):
            field("Pattern", pattern) { rule = .regex(pattern: $0, template: template) }
            field("Replacement ($1 = group 1)", template) { rule = .regex(pattern: pattern, template: $0) }
            if (try? NSRegularExpression(pattern: pattern)) == nil {
                Text("This pattern isn't valid.").font(.caption).foregroundStyle(.red)
            }
        case .prefix(let p):
            field("Prefix", p) { rule = .prefix($0) }
        case .suffix(let s):
            field("Suffix", s) { rule = .suffix($0) }
        case .number(let start, let step, let padding, let atStart, let sep):
            Stepper("Start at \(start)", value: Binding(get: { start }, set: { rule = .number(start: $0, step: step, padding: padding, atStart: atStart, separator: sep) }), in: 0...100_000)
            Stepper("Step \(step)", value: Binding(get: { step }, set: { rule = .number(start: start, step: $0, padding: padding, atStart: atStart, separator: sep) }), in: 1...1000)
            Stepper("Digits \(padding)", value: Binding(get: { padding }, set: { rule = .number(start: start, step: step, padding: $0, atStart: atStart, separator: sep) }), in: 1...8)
            Toggle("Put Before the Name", isOn: Binding(get: { atStart }, set: { rule = .number(start: start, step: step, padding: padding, atStart: $0, separator: sep) }))
            field("Separator", sep) { rule = .number(start: start, step: step, padding: padding, atStart: atStart, separator: $0) }
        case .changeCase(let style):
            Picker("Case", selection: Binding(get: { style }, set: { rule = .changeCase($0) })) {
                ForEach(RenameRule.CaseStyle.allCases) { Text($0.title).tag($0) }
            }
        case .date(let source, let format, let atStart, let sep):
            Picker("Date", selection: Binding(get: { source }, set: { rule = .date(source: $0, format: format, atStart: atStart, separator: sep) })) {
                ForEach(RenameRule.DateSource.allCases) { Text($0.title).tag($0) }
            }
            field("Format (yyyy-MM-dd HH.mm)", format) { rule = .date(source: source, format: $0, atStart: atStart, separator: sep) }
            Toggle("Put Before the Name", isOn: Binding(get: { atStart }, set: { rule = .date(source: source, format: format, atStart: $0, separator: sep) }))
            field("Separator", sep) { rule = .date(source: source, format: format, atStart: atStart, separator: $0) }
        case .remove(let chars):
            field("Characters to Remove", chars) { rule = .remove(characters: $0) }
        case .trim:
            Text("Removes spaces at the ends and doubles inside.").font(.caption).foregroundStyle(.secondary)
        case .transliterate:
            Text("é → e, ü → u, ß → ss, Cyrillic and Greek to Latin letters.").font(.caption).foregroundStyle(.secondary)
        case .changeExtension(let e):
            field("New Extension", e) { rule = .changeExtension($0) }
        }
    }

    private func field(_ title: String, _ value: String, _ set: @escaping (String) -> Void) -> some View {
        TextField(title, text: Binding(get: { value }, set: set))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }
}
