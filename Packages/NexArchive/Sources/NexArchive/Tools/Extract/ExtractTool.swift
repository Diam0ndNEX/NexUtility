import SwiftUI
import NexCore
import NexUI

/// Archives › Extract Archive.
public enum ExtractTool {
    public static let id = "archives.extract"
    public static let info = ToolInfo(
        id: id,
        title: "Extract Archive",
        subtitle: "Unpack zip, rar, 7z, tar, gz, xz, zst, iso, cab and more, with passwords and multi-part sets",
        symbol: "archivebox",
        category: .archives,
        keywords: ["unzip", "unrar", "un7z", "untar", "decompress", "extract", "zip", "rar", "rar5", "7z", "7-zip", "tar",
                   "gz", "gzip", "tgz", "bz2", "xz", "zst", "zstd", "lz4", "iso", "cab", "cpio", "lha", "multipart",
                   "part1", "001", "password", "open archive"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ExtractToolView() } }
}

struct ExtractToolView: View {
    var initial: [[URL]] = []
    @State private var archives: [[URL]] = []
    @State private var options = OptionsStore.load("extract", ExtractOperation.Options())
    @State private var result: ExtractResult?
    @State private var error: String?
    @State private var askPassword = false
    @State private var wrongPassword = false
    @State private var password: String?

    var body: some View {
        ToolScreen(runTitle: archives.count > 1 ? "Extract \(archives.count) Archives" : "Extract", canRun: !archives.isEmpty,
                   run: { await extract() }) {
            ArchiveInput(archives: $archives)
            if archives.count == 1, let set = archives.first {
                NavigationLink { ArchiveBrowserView(volumes: set) } label: { Label("Preview Contents", systemImage: "list.bullet.indent") }
            }
        } options: {
            Picker("Save To", selection: $options.destination) {
                ForEach(ExtractDestination.allCases) { Text($0.title).tag($0) }
            }
            Picker("Folder", selection: $options.folderRule) {
                ForEach(ExtractFolderRule.allCases) { Text($0.title).tag($0) }
            }
            Picker("Existing Files", selection: $options.existing) {
                ForEach(ExistingFiles.allCases) { Text($0.title).tag($0) }
            }
            Picker("Name Encoding", selection: $options.encoding) {
                ForEach(NameEncoding.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Extract Archives Inside", isOn: $options.extractNested)
            Toggle("Delete Archive After", isOn: $options.deleteArchive)
            Toggle("Keep Modification Dates", isOn: $options.keepDates)
            Toggle("Without Folders (Flatten)", isOn: $options.flatten)
            Toggle("Keep Safe Symlinks", isOn: $options.keepSymlinks)
            Toggle("Zip Bomb Guard", isOn: $options.bombGuard)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: ExtractTool.id)
            if let r = result {
                Label("Extracted \(r.fileCount) file\(r.fileCount == 1 ? "" : "s") · \(ByteFormat.string(Int64(clamping: r.bytes)))",
                      systemImage: r.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(r.problems.isEmpty ? .green : .orange)
                if r.skippedExisting > 0 { Text("\(r.skippedExisting) item(s) skipped: already there.").font(.footnote) }
                ForEach(r.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                ResultFilesView(r.outputs)
                ProblemList(problems: r.problems)
            } else if error == nil, archives.isEmpty {
                Text("Choose an archive, then Extract. Results go to NexUtility Output in Files.").foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { archives = ArchiveFiles.group($0); result = nil }
        .passwordPrompt(isPresented: $askPassword, wrong: wrongPassword) { pw in
            password = pw
            Task { await extract() }
        }
        .onChange(of: options) { OptionsStore.save("extract", options) }
        .onChange(of: archives) { password = nil; result = nil; error = nil }
        .onAppear {
            if archives.isEmpty {
                if !initial.isEmpty { archives = initial } else if let demo = DemoSamples.archive() { archives = [[demo]] }
            }
        }
    }

    private func extract() async {
        error = nil
        result = nil
        let op = ExtractOperation(archives: archives, password: password)
        let title = archives.count == 1 ? (archives[0].first?.lastPathComponent ?? "Archive") : "\(archives.count) archives"
        let big = archives.flatMap { $0 }.reduce(UInt64(0)) { $0 + CreateOperation.size(of: $1) } > 200_000_000
        do {
            result = try await JobRunner.shared.run(op, options: options, title: "Extract \(title)", background: big) { r in
                JobSummary("Extracted \(r.fileCount) files" + (r.problems.isEmpty ? "" : ", \(r.problems.count) problems"), outputs: r.outputs)
            }
            Haptics.success()
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
