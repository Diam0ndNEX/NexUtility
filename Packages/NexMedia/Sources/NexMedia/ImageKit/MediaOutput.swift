import Foundation
import Photos
import NexCore

/// Where image tools put results, and saving to Photos.
public enum MediaOutput {
    /// The output folder from Settings (security-scoped bookmark), else Documents/NexUtility Output.
    /// `sub` adds a per-tool subfolder ("Converted", "Redacted"...).
    public static func folder(_ sub: String) -> URL {
        var base = NexPaths.defaultOutputFolder
        if let data = UserDefaults.standard.data(forKey: SettingsKey.outputFolderBookmark) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                base = url
            }
        }
        return base.appendingPathComponent(sub, isDirectory: true)
    }

    /// Runs `body` with access to the output folder (needed when it is outside the app).
    public static func withAccess<T>(_ folder: URL, _ body: () throws -> T) rethrows -> T {
        try SecurityScoped.access(folder.deletingLastPathComponent(), body)
    }

    /// Fills a naming template: {name} original name, {n} index (1-based), {date} yyyy-MM-dd, {w}x{h} size.
    public static func fileName(template: String, original: URL, index: Int, width: Int = 0, height: Int = 0, ext: String) -> String {
        let base = original.deletingPathExtension().lastPathComponent
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var name = template.isEmpty ? "{name}" : template
        name = name.replacingOccurrences(of: "{name}", with: base)
            .replacingOccurrences(of: "{n}", with: String(index))
            .replacingOccurrences(of: "{date}", with: f.string(from: Date()))
            .replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height))
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return "\(cleaned.isEmpty ? base : cleaned).\(ext)"
    }

    public static func fileSize(_ url: URL) -> Int64 {
        let v = SecurityScoped.access(url) { try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        return Int64(v ?? 0)
    }
}

/// Saves files to the photo library (add-only permission).
public enum PhotoLibrarySaver {
    public enum SaveError: LocalizedError {
        case denied
        public var errorDescription: String? {
            "NexUtility may not add to Photos. Allow it in Settings › Privacy & Security › Photos."
        }
    }

    public static func save(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                let req = PHAssetCreationRequest.forAsset()
                let isVideo = ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
                let opts = PHAssetResourceCreationOptions()
                opts.originalFilename = url.lastPathComponent
                req.addResource(with: isVideo ? .video : .photo, fileURL: url, options: opts)
            }
        }
    }
}
