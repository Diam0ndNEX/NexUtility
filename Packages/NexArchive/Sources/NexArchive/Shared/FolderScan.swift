import Foundation
import NexCore

/// Folder scans for the Duplicate Finder, Large File Finder and Storage Stats.
public enum FolderScan {
    public struct File: Sendable, Hashable, Identifiable {
        public var id: URL { url }
        public let url: URL
        public let size: Int64
        public let modified: Date
        public let kind: FileKind
    }

    public enum FileKind: String, Sendable, CaseIterable, Identifiable {
        case images, videos, audio, documents, archives, code, other
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .images: "photo"
            case .videos: "film"
            case .audio: "waveform"
            case .documents: "doc.richtext"
            case .archives: "archivebox"
            case .code: "chevron.left.forwardslash.chevron.right"
            case .other: "doc"
            }
        }

        static func of(_ url: URL) -> FileKind {
            let e = url.pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "raw", "dng", "cr2", "nef", "arw", "avif", "svg"].contains(e) { return .images }
            if ["mov", "mp4", "m4v", "mkv", "avi", "webm", "3gp", "wmv", "flv", "mts", "m2ts"].contains(e) { return .videos }
            if ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "caf", "wma", "alac"].contains(e) { return .audio }
            if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "md", "csv", "epub", "odt", "ods", "odp"].contains(e) { return .documents }
            if ArchiveFiles.isArchive(url) { return .archives }
            if ["swift", "js", "ts", "py", "c", "h", "cpp", "java", "kt", "go", "rs", "rb", "php", "html", "css", "json", "xml", "yml", "yaml", "sh"].contains(e) { return .code }
            return .other
        }
    }

    /// Every regular file under `folder` (hidden files and packages' insides skipped).
    public static func files(in folder: URL, cancel: CancelFlag? = nil, progress: ((Int) -> Void)? = nil) throws -> [File] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [File] = []
        for case let url as URL in e {
            if cancel?.isCancelled == true { throw CancellationError() }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            out.append(File(url: url, size: Int64(v.fileSize ?? v.totalFileAllocatedSize ?? 0),
                            modified: v.contentModificationDate ?? .distantPast, kind: FileKind.of(url)))
            if out.count % 500 == 0 { progress?(out.count) }
        }
        return out
    }
}
