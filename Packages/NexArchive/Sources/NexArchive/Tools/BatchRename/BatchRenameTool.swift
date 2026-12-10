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
        keywords: ["rename", "bulk rename", "batch", "numbering", "sequence", "find replace", "regex", "extension", "prefix", "suffix"]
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

    var body: some View {
        ToolScreen(runTitle: "Rename \(changing) File\(changing == 1 ? "" : "s")", canRun: changing > 0, run: { await apply() }) {
            FolderPickerButton("Choose Folder") { url in
                folder = url
                load(folder: url)
            }
            if let folder { Label(folder.lastPathComponent, systemImage: "folder").lineLimit(1) }
            if files.isEmpty {
                Text("Pick a folder from Files or iCloud Drive. Every file in it is renamed with the rules.").font(.footnote).foregroundStyle(.secondary)
            }
        } options: {
            TextField("Find", text: $rules.find).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Replace With", text: $rules.replace).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Regular Expression", isOn: $rules.useRegex)
            Toggle("Ignore Case", isOn: $rules.ignoreCase)
            TextField("Add Before", text: $rules.prefix).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Add After", text: $rules.suffix).autocorrectionDisabled().textInputAutocapitalization(.never)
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
                Stepper("\(rules.digits) Digits", value: $rules.digits, in: 1...6)
                TextField("Separator", text: $rules.separator).autocorrectionDisabled()
            }
            Toggle("Date in Front (yyyy-MM-dd)", isOn: $rules.datePrefix)
            TextField("New Extension (optional)", text: $rules.newExtension).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Reset Rules") { rules = RenameRules() }
        } result: {
            if let error { ErrorText(error) }
            if let message { Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            ForEach(plans) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack {
                        Text(p.newName).font(.callout).lineLimit(1).foregroundStyle(p.problem != nil ? .red : (p.changes ? .primary : .secondary))
                        if let problem = p.problem { Spacer(); Text(problem).font(.caption2).foregroundStyle(.red) }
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

    private var changing: Int { plans.filter { $0.changes && $0.problem == nil }.count }

    private func load(folder: URL) {
        files = SecurityScoped.access(folder) {
            FileOps.list(folder, sort: .name).filter { !$0.isFolder }.map(\.url)
        }
        message = nil
        replan()
    }

    private func replan() {
        let scope = folder
        plans = FileAccess.accessing(scope.map { [$0] } ?? []) { BatchRename.plan(files, rules: rules) }
    }

    private func apply() async {
        error = nil
        do {
            let renamed = try FileAccess.accessing(folder.map { [$0] } ?? []) { try BatchRename.apply(plans) }
            message = "Renamed \(renamed.count) file\(renamed.count == 1 ? "" : "s")."
            Haptics.success()
            if let folder { load(folder: folder) } else {
                // Files given by the Files tab: follow the new names.
                var map: [URL: URL] = [:]
                for p in plans where p.changes && p.problem == nil {
                    map[p.url] = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
                }
                files = files.map { map[$0] ?? $0 }
                replan()
            }
            onDone?()
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
