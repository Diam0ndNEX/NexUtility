import AppIntents
import Foundation
import UniformTypeIdentifiers
import NexCore

/// Formats offered in Shortcuts.
enum ArchiveFormatOption: String, AppEnum {
    case zip, sevenZip, tarGz, tarXz, tarZst

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Archive Format" }
    static var caseDisplayRepresentations: [ArchiveFormatOption: DisplayRepresentation] {
        [.zip: "ZIP", .sevenZip: "7z", .tarGz: "TAR.GZ", .tarXz: "TAR.XZ", .tarZst: "TAR.ZST"]
    }

    var format: ArchiveFormat {
        switch self {
        case .zip: .zip
        case .sevenZip: .sevenZip
        case .tarGz: .tarGz
        case .tarXz: .tarXz
        case .tarZst: .tarZst
        }
    }
}

enum IntentFiles {
    /// A file URL for an IntentFile (writes its data to a temporary folder when Shortcuts passed only data).
    static func url(for file: IntentFile) throws -> URL {
        if let u = file.fileURL { return u }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("IntentInput/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = file.filename.isEmpty ? "File" : file.filename
        let url = dir.appendingPathComponent(name)
        try file.data.write(to: url)
        return url
    }

    /// Every regular file under the given items (folders expanded), at most `limit`.
    static func files(under urls: [URL], limit: Int = 1000) -> [URL] {
        var out: [URL] = []
        for u in urls {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !isDir { out.append(u); continue }
            if let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey]) {
                for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    out.append(f)
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }
}

/// Shortcuts: Extract Archive.
struct ExtractArchiveIntent: AppIntent {
    static var title: LocalizedStringResource { "Extract Archive" }
    static var description: IntentDescription {
        IntentDescription("Extracts a zip, rar, 7z, tar, gz or other archive into NexUtility Output and returns its files.")
    }

    @Parameter(title: "Archive") var archive: IntentFile
    @Parameter(title: "Password") var password: String?

    static var parameterSummary: some ParameterSummary { Summary("Extract \(\.$archive)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let url = try IntentFiles.url(for: archive)
        var options = ExtractOperation.Options()
        options.folderRule = .always
        options.destination = .outputFolder
        let op = ExtractOperation(archives: [[url]], password: password)
        let result = try await JobRunner.shared.run(op, options: options, title: "Extract \(url.lastPathComponent)") { r in
            JobSummary("Extracted \(r.fileCount) files (Shortcuts)", outputs: r.outputs)
        }
        let files = IntentFiles.files(under: result.outputs).map { IntentFile(fileURL: $0, filename: $0.lastPathComponent) }
        return .result(value: files)
    }
}

/// Shortcuts: Create Archive.
struct CreateArchiveIntent: AppIntent {
    static var title: LocalizedStringResource { "Create Archive" }
    static var description: IntentDescription {
        IntentDescription("Compresses files into a zip, 7z or tar archive, optionally with a password (zip and 7z).")
    }

    @Parameter(title: "Files") var files: [IntentFile]
    @Parameter(title: "Format", default: .zip) var format: ArchiveFormatOption
    @Parameter(title: "Name") var name: String?
    @Parameter(title: "Password") var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Compress \(\.$files) as \(\.$format)") {
            \.$name
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let urls = try files.map { try IntentFiles.url(for: $0) }
        var options = CreateOperation.Options()
        options.format = format.format
        options.name = name ?? ""
        options.excludeJunk = true
        let pw = (password ?? "").isEmpty ? nil : password
        if pw != nil, !options.format.supportsPassword { throw JobFailure("Only ZIP and 7z can have a password.") }
        let op = CreateOperation(sources: urls, password: pw)
        let result = try await JobRunner.shared.run(op, options: options, title: "Compress \(urls.count) file(s)") { r in
            JobSummary("Created \(r.files.first?.lastPathComponent ?? "archive") (Shortcuts)", outputs: r.files)
        }
        guard let out = result.files.first else { throw JobFailure("Nothing was created.") }
        return .result(value: IntentFile(fileURL: out, filename: out.lastPathComponent))
    }
}

/// Shortcuts: Test Archive (returns true when every file is intact).
struct TestArchiveIntent: AppIntent {
    static var title: LocalizedStringResource { "Test Archive" }
    static var description: IntentDescription {
        IntentDescription("Checks that every file in an archive decodes and its checksum matches. Returns true when it's intact.")
    }

    @Parameter(title: "Archive") var archive: IntentFile
    @Parameter(title: "Password") var password: String?

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let url = try IntentFiles.url(for: archive)
        let reports = try await JobRunner.shared.run(TestOperation(archives: [[url]], password: password), options: .init(),
                                                     title: "Test \(url.lastPathComponent)") { rs in
            JobSummary(rs.allSatisfy(\.isOK) ? "Archive OK (Shortcuts)" : "Archive damaged (Shortcuts)")
        }
        return .result(value: reports.allSatisfy(\.isOK))
    }
}
