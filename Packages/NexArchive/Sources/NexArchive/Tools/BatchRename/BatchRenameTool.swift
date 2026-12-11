import SwiftUI
import NexCore
import NexUI

/// Archives › Batch Rename.
public enum BatchRenameTool {
    public static let id = "archives.batch-rename"
    public static let info = ToolInfo(
        id: id,
        title: "Batch Rename",
        subtitle: "Rename many files at once: find and replace, numbers, dates, case and extensions, with a live preview",
        symbol: "pencil.and.list.clipboard",
        category: .archives,
        keywords: ["rename", "bulk rename", "batch", "numbering", "sequence", "find replace", "regex", "extension", "prefix", "suffix", "date taken", "accents", "undo"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { BatchRenameView() } }
}

struct BatchRenameView: View {
    var initial: [URL] = []
    var onDone: (() -> Void)?
    @State private var folder: URL?
    @State private var files: [URL] = []
    @State private var rules = OptionsStore.load("batch-rename", RenameRules())
    @State private var plans: [RenamePlan] = []
    @State private var message: String?
    @State private var error: String?
    @State private var lastRename: (record: BatchRenameOperation.Record, folder: URL)?

    var body: some View {
        ToolScreen(runTitle: "Rename \(changing) File\(changing == 1 ? "" : "s")", canRun: changing > 0, run: { await apply() }) {
            FolderPickerButton("Choose Folder") { url in
                folder = url
                load(folder: url)
            }
            if let folder { Label(folder.lastPathComponent, systemImage: "folder").lineLimit(1) }
            if files.isEmpty {
                Text("Pick a folder from Files or iCloud Drive. Its files are renamed with the rules; nothing changes until you tap Rename.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("\(plans.count) of \(files.count) files match").font(.footnote).foregroundStyle(.secondary)
            }
        } options: {
            Menu {
                ForEach(RenameRules.presets.indices, id: \.self) { i in
                    Button(RenameRules.presets[i].0) { rules = RenameRules.presets[i].1 }
                }
                Button("Reset Rules") { rules = RenameRules() }
            } label: { Label("Presets", systemImage: "slider.horizontal.3") }
            TextField("Only These Types (jpg, heic)", text: $rules.fileTypes).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Find", text: $rules.find).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Replace With", text: $rules.replace).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Regular Expression", isOn: $rules.useRegex)
            Toggle("Ignore Case", isOn: $rules.ignoreCase)
            TextField("Remove Characters", text: $rules.removeCharacters).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Remove Accents (é → e)", isOn: $rules.removeAccents)
            Picker("Case", selection: $rules.caseStyle) {
                ForEach(RenameRules.Case.allCases) { Text($0.title).tag($0) }
            }
            Picker("Numbers", selection: $rules.numbers) {
                ForEach(RenameRules.NumberPosition.allCases) { Text($0.title).tag($0) }
            }
            if rules.numbers != .none {
                if rules.numbers == .replace {
                    TextField("New Name", text: $rules.baseName).autocorrectionDisabled()
                }
                Stepper("Start at \(rules.start)", value: $rules.start, in: 0...99_999)
                Stepper("Step \(rules.step)", value: $rules.step, in: 1...100)
                Stepper("\(rules.digits) Digits", value: $rules.digits, in: 1...6)
                TextField("Separator", text: $rules.separator).autocorrectionDisabled()
            }
            Toggle("Date in Front", isOn: $rules.datePrefix)
            if rules.datePrefix {
                Picker("Date", selection: $rules.dateSource) {
                    ForEach(RenameRule.DateSource.allCases) { Text($0.title).tag($0) }
                }
                TextField("Date Format", text: $rules.dateFormat).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            TextField("Add Before", text: $rules.prefix).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Add After", text: $rules.suffix).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("New Extension (optional)", text: $rules.newExtension).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Tidy Spaces", isOn: $rules.trimSpaces)
            Picker("If a Name Is Taken", selection: $rules.collision) {
                ForEach(RenameCollision.allCases) { Text($0.title).tag($0) }
            }
        } result: {
            if let error { ErrorText(error) }
            if let message {
                Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if lastRename != nil { Button("Undo Rename", systemImage: "arrow.uturn.backward") { undo() } }
            }
            ToolJobProgress(toolID: BatchRenameTool.id)
            ForEach(plans) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack {
                        Text(p.newName).font(.callout).lineLimit(1).foregroundStyle(p.problem != nil ? .orange : (p.changes ? .primary : .secondary))
                        if let problem = p.problem { Spacer(); Text(problem).font(.caption2).foregroundStyle(.orange) }
                    }
                }
            }
        }
        .onChange(of: rules) { OptionsStore.save("batch-rename", rules); replan() }
        .onAppear {
            if files.isEmpty {
                if !initial.isEmpty { files = initial; replan() } else if DemoMode.isActive {
                    let f = DemoSamples.sourceFolder().appendingPathComponent("Day 1")
                    folder = f
                    load(folder: f)
                }
            }
        }
    }

    private var changing: Int {
        plans.filter { $0.changes && !($0.problem != nil && rules.collision != .addSuffix) }.count
    }

    private func load(folder: URL) {
        files = SecurityScoped.access(folder) {
            FileOps.list(folder, sort: .name).filter { !$0.isFolder }.map(\.url)
        }
        message = nil
        lastRename = nil
        replan()
    }

    private func replan() {
        plans = FileAccess.accessing(folder.map { [$0] } ?? []) { BatchRename.plan(files, rules: rules) }
    }

    private func apply() async {
        error = nil
        let targets = plans.filter(\.changes).map(\.url)
        guard let dir = folder ?? targets.first?.deletingLastPathComponent() else { return }
        let items = FileAccess.accessing([dir]) { targets.map { RenameItem.read($0) } }
        var options = BatchRenameOperation.Options()
        options.rules = rules.stack
        options.collision = rules.collision
        do {
            let record = try await JobRunner.shared.run(BatchRenameOperation(folder: dir, items: items), options: options,
                                                        title: "Rename \(items.count) files") { r in
                JobSummary("Renamed \(r.renamed.count) files", outputs: Array(r.renamed.values))
            }
            lastRename = (record, dir)
            message = "Renamed \(record.renamed.count) file\(record.renamed.count == 1 ? "" : "s")."
            Haptics.success()
            follow(record.renamed)
            onDone?()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }

    private func undo() {
        guard let last = lastRename else { return }
        do {
            let n = try BatchRenameOperation.undo(last.record, folder: last.folder)
            message = "Put back \(n) name\(n == 1 ? "" : "s")."
            var back: [URL: URL] = [:]
            for (old, new) in last.record.renamed { back[new] = old }
            lastRename = nil
            follow(back)
            onDone?()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Keeps the file list pointing at the files after a rename or undo.
    private func follow(_ map: [URL: URL]) {
        if let folder { files = SecurityScoped.access(folder) { FileOps.list(folder, sort: .name).filter { !$0.isFolder }.map(\.url) } }
        else { files = files.map { map[$0] ?? $0 } }
        replan()
    }
}
