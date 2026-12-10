import SwiftUI
import NexCore
import NexUI

/// Archives › Create Archive.
public enum CreateTool {
    public static let id = "archives.create"
    public static let info = ToolInfo(
        id: id,
        title: "Create Archive",
        subtitle: "Compress files and folders to zip, 7z, tar.gz, tar.xz and more, with AES passwords and splitting",
        symbol: "archivebox.fill",
        category: .archives,
        keywords: ["zip", "compress", "7z", "7-zip", "tar", "tar.gz", "tgz", "tar.xz", "zst", "zstd", "bz2", "lz4", "iso",
                   "password", "encrypt", "aes", "split", "volumes", "archive", "pack", "presets"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CreateToolView() } }
}

struct CreateToolView: View {
    var initial: [URL] = []
    var folder: URL?
    @State private var sources: [URL] = []
    @State private var options = OptionsStore.load("create", CreateOperation.Options())
    @State private var password = ""
    @State private var showPassword = false
    @State private var result: CreateResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Create \(options.format.title.components(separatedBy: " ").first ?? "")", canRun: canRun,
                   run: { await create() }) {
            FilePickerButton("Add Files") { add($0) }
            FolderPickerButton("Add Folder") { add([$0]) }
            ForEach(sources, id: \.self) { url in
                Label(url.lastPathComponent, systemImage: isFolder(url) ? "folder" : "doc").lineLimit(1)
            }
            .onDelete { sources.remove(atOffsets: $0) }
            if !sources.isEmpty { Button("Clear", role: .destructive) { sources = []; result = nil } }
        } options: {
            Menu {
                ForEach(CreatePreset.allCases) { preset in
                    Button { preset.apply(to: &options) } label: { Text(preset.title); Text(preset.subtitle) }
                }
            } label: { Label("Presets", systemImage: "slider.horizontal.3") }
            Picker("Format", selection: $options.format) {
                ForEach(formats) { Text($0.title).tag($0) }
            }
            if options.format.supportsLevel {
                VStack(alignment: .leading) {
                    Text("Compression: \(levelName)").font(.subheadline)
                    Slider(value: Binding(get: { Double(options.level) }, set: { options.level = Int($0.rounded()) }), in: 0...9, step: 1)
                }
            }
            if options.format.supportsPassword {
                HStack {
                    Group {
                        if showPassword { TextField("Password (optional)", text: $password) } else { SecureField("Password (optional)", text: $password) }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showPassword ? "Hide Password" : "Show Password")
                }
                if options.format == .zip, !password.isEmpty {
                    Picker("Encryption", selection: $options.zipEncryption) {
                        ForEach(ZipEncryption.allCases) { Text($0.title).tag($0) }
                    }
                }
                if options.format == .sevenZip {
                    if !password.isEmpty { Toggle("Encrypt File Names", isOn: $options.encryptNames) }
                    Toggle("Solid Archive", isOn: $options.solid)
                }
            }
            if !options.format.isSingleFile {
                Picker("Split Into Parts", selection: $options.splitSize) {
                    ForEach(SplitSize.presets) { Text($0.title).tag($0.bytes) }
                }
            }
            TextField("Name (optional)", text: $options.name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("Save To", selection: $options.destination) {
                ForEach(CreateDestination.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Leave Out Mac and Windows Junk", isOn: $options.excludeJunk)
            Toggle("Include Hidden Files", isOn: $options.includeHidden)
            Toggle("Keep Modification Dates", isOn: $options.keepDates)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: CreateTool.id)
            if let r = result {
                Label("\(r.itemCount) file\(r.itemCount == 1 ? "" : "s") · \(ByteFormat.string(Int64(clamping: r.inputBytes))) → \(ByteFormat.string(Int64(clamping: r.outputBytes)))",
                      systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if let ratio = r.ratio { Text("Saved \(max(0, Int(((1 - ratio) * 100).rounded())))%").font(.footnote).foregroundStyle(.secondary) }
                ForEach(r.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                ResultFilesView(r.files)
            } else if error == nil, sources.isEmpty {
                Text("Add files or folders from Files or iCloud Drive, then Create.").foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { add($0) }
        .onChange(of: options) {
            if !formats.contains(options.format) { options.format = .zip }
            OptionsStore.save("create", options)
        }
        .onAppear {
            if sources.isEmpty {
                if !initial.isEmpty { sources = initial } else if DemoMode.isActive { sources = [DemoSamples.sourceFolder()] }
            }
        }
    }

    private var formats: [ArchiveFormat] {
        let single = sources.count == 1 && !isFolder(sources[0])
        return single ? ArchiveFormat.multiFile + [.gz, .xz, .zst, .bz2, .lz4] : ArchiveFormat.multiFile
    }

    private var canRun: Bool {
        !sources.isEmpty && (password.isEmpty || options.format.supportsPassword)
    }

    private var levelName: String {
        switch options.level {
        case 0: "Store (no compression)"
        case 1...2: "Fastest"
        case 3...4: "Fast"
        case 5...6: "Normal"
        case 7...8: "Maximum"
        default: "Ultra"
        }
    }

    private func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false }

    private func add(_ urls: [URL]) {
        for u in urls where !sources.contains(u) { sources.append(u) }
        result = nil
    }

    private func create() async {
        error = nil
        result = nil
        let pw = options.format.supportsPassword ? password : ""
        let op = CreateOperation(sources: sources, password: pw.isEmpty ? nil : pw, folder: folder)
        let title = sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) items"
        do {
            let big = sources.contains(where: isFolder) || sources.reduce(UInt64(0)) { $0 + CreateOperation.size(of: $1) } > 200_000_000
            result = try await JobRunner.shared.run(op, options: options, title: "Compress \(title)", background: big) { r in
                JobSummary("Created \(r.files.first?.lastPathComponent ?? "archive") (\(ByteFormat.string(Int64(clamping: r.outputBytes))))", outputs: r.files)
            }
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
