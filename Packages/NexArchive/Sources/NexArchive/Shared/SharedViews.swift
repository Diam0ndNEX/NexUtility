import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Saves a tool's options between launches (JSON in UserDefaults under "archives.<tool>.options").
enum OptionsStore {
    static func load<T: Codable>(_ key: String, _ fallback: T) -> T {
        guard let data = UserDefaults.standard.data(forKey: "archives.\(key).options"),
              let value = try? JSONDecoder().decode(T.self, from: data) else { return fallback }
        return value
    }
    static func save<T: Codable>(_ key: String, _ value: T) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "archives.\(key).options") }
    }
}

/// Progress of this tool's running job, with Cancel.
struct ToolJobProgress: View {
    let toolID: String
    @State private var runner = JobRunner.shared
    var body: some View {
        if let job = runner.activeJobs.first(where: { $0.toolID == toolID }) {
            VStack(alignment: .leading, spacing: 6) {
                if let f = job.progress.fraction {
                    ProgressView(value: f) { Text(job.progress.message).font(.caption).lineLimit(1) }
                } else {
                    ProgressView { Text(job.progress.message.isEmpty ? "Working…" : job.progress.message).font(.caption).lineLimit(1) }
                }
                Button("Cancel", role: .cancel) { job.cancel() }
            }
        }
    }
}

/// A picked archive (one file or a multi-part set) shown as one row.
struct ArchiveSetRow: View {
    let volumes: [URL]
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: volumes.count > 1 ? "square.stack.3d.up" : "archivebox")
                .font(.title3).foregroundStyle(.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(volumes.first?.lastPathComponent ?? "").lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var detail: String {
        let size = volumes.reduce(Int64(0)) { $0 + Int64(CreateOperation.size(of: $1)) }
        let parts = volumes.count > 1 ? "\(volumes.count) parts · " : ""
        let missing = ArchiveFiles.missingParts(volumes)
        let warn = missing.isEmpty ? "" : " · part \(missing.map(String.init).joined(separator: ", ")) missing"
        return parts + ByteFormat.string(size) + warn
    }
}

/// Lists picked archives and lets the user add more or clear them.
struct ArchiveInput: View {
    @Binding var archives: [[URL]]
    var multiple = true
    var title = "Choose Archives"

    var body: some View {
        FilePickerButton(multiple ? title : "Choose Archive", types: [.item], multiple: true) { urls in
            let groups = ArchiveFiles.group(urls)
            archives = multiple ? groups : Array(groups.prefix(1))
        }
        ForEach(archives, id: \.self) { set in ArchiveSetRow(volumes: set) }
            .onDelete { archives.remove(atOffsets: $0) }
        if archives.isEmpty {
            Text("Pick an archive from Files or iCloud Drive. For a multi-part archive, select all its parts together.")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Button("Clear", role: .destructive) { archives = [] }
        }
    }
}

/// Asks for an archive password. `wrong` shows the "wrong password" hint.
struct PasswordPrompt: ViewModifier {
    @Binding var isPresented: Bool
    let wrong: Bool
    let onSubmit: (String) -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content.alert(wrong ? "Wrong Password" : "Password Needed", isPresented: $isPresented) {
            SecureField("Password", text: $text)
            Button("Open") { let t = text; text = ""; onSubmit(t) }
            Button("Cancel", role: .cancel) { text = "" }
        } message: {
            Text(wrong ? "That password didn't work. Try again." : "This archive is encrypted.")
        }
    }
}

extension View {
    func passwordPrompt(isPresented: Binding<Bool>, wrong: Bool, onSubmit: @escaping (String) -> Void) -> some View {
        modifier(PasswordPrompt(isPresented: isPresented, wrong: wrong, onSubmit: onSubmit))
    }
}

/// Entry problems after extract/test/repair.
struct ProblemList: View {
    let problems: [EntryReport]
    var body: some View {
        if !problems.isEmpty {
            DisclosureGroup("\(problems.count) item\(problems.count == 1 ? "" : "s") with problems") {
                ForEach(Array(problems.prefix(200).enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.path).font(.caption.monospaced()).lineLimit(2)
                        Text(p.message ?? p.outcome.title).font(.caption2).foregroundStyle(p.outcome.isProblem ? .red : .secondary)
                    }
                }
                if problems.count > 200 { Text("and \(problems.count - 200) more").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Picks a folder (Files, iCloud Drive, a USB drive).
struct FolderPickerButton: View {
    let title: String
    let onPick: (URL) -> Void
    @State private var showing = false
    init(_ title: String = "Choose Folder", onPick: @escaping (URL) -> Void) { self.title = title; self.onPick = onPick }
    var body: some View {
        Button { showing = true } label: { Label(title, systemImage: "folder.badge.plus") }
            .fileImporter(isPresented: $showing, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let u = urls.first { onPick(u) }
            }
    }
}

/// Sample files for the UI tour (only in demo mode, only inside the app's own Documents).
enum DemoSamples {
    static var folder: URL { NexPaths.documents.appendingPathComponent("Samples", isDirectory: true) }

    /// A small zip made with the app's own engine. Returns nil outside demo mode.
    static func archive() -> URL? {
        guard DemoMode.isActive else { return nil }
        let fm = FileManager.default
        let zip = folder.appendingPathComponent("Holiday Photos.zip")
        if fm.fileExists(atPath: zip.path) { return zip }
        let src = sourceFolder()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let collected = try? CreateOperation.collectItems([src], excludeJunk: true, includeHidden: false) else { return nil }
        var s = EngineCreateSettings()
        s.format = .zip
        try? ArchiveEngine.create(zip, items: collected.0, settings: s)
        return fm.fileExists(atPath: zip.path) ? zip : nil
    }

    /// A folder with a few files (demo input for Create, rename, finders).
    static func sourceFolder() -> URL {
        let fm = FileManager.default
        let src = folder.appendingPathComponent("Holiday Photos", isDirectory: true)
        if fm.fileExists(atPath: src.path) { return src }
        try? fm.createDirectory(at: src.appendingPathComponent("Day 1", isDirectory: true), withIntermediateDirectories: true)
        try? fm.createDirectory(at: src.appendingPathComponent("Day 2", isDirectory: true), withIntermediateDirectories: true)
        let text = String(repeating: "NexUtility sample line for the archive tools.\n", count: 400)
        for (path, n) in [("Day 1/IMG_0001.txt", 1), ("Day 1/IMG_0002.txt", 2), ("Day 2/IMG_0003.txt", 3),
                          ("Day 2/IMG_0003 copy.txt", 3), ("Notes.md", 4), ("Itinerary.csv", 5)] {
            try? Data((text + "\(n)\n").utf8).write(to: src.appendingPathComponent(path))
        }
        return src
    }
}
