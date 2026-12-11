import Foundation
import AVFoundation
import NexCore

/// AVAssetExportSession helpers: lossless "copy" exports (no re-encoding) for trims, joins and audio extraction.
enum MediaExport {
    /// Copies the streams of `asset` into a new file without re-encoding. Cuts are frame accurate (edit lists).
    static func passthrough(_ asset: AVAsset, to url: URL, fileType: AVFileType, audioMix: AVAudioMix? = nil,
                            metadata: [AVMetadataItem]? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await export(asset, preset: AVAssetExportPresetPassthrough, to: url, fileType: fileType, audioMix: audioMix,
                         metadata: metadata, progress: progress)
    }

    static func export(_ asset: AVAsset, preset: String, to url: URL, fileType: AVFileType, audioMix: AVAudioMix? = nil,
                       metadata: [AVMetadataItem]? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw MediaError("This file can't be exported without re-encoding.")
        }
        guard session.supportedFileTypes.contains(fileType) else {
            throw MediaError("The streams in this file can't be copied into .\(url.pathExtension) without re-encoding.")
        }
        if let audioMix { session.audioMix = audioMix }
        if let metadata { session.metadata = metadata }
        session.shouldOptimizeForNetworkUse = fileType == .mp4 || fileType == .m4v
        try? FileManager.default.removeItem(at: url)
        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await session.export(to: url, as: fileType)
            progress(1)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: url)
            if Task.isCancelled { throw CancellationError() }
            throw MediaError("Export failed: \(MediaTranscoder.describe(error))")
        }
    }
}

/// Where results go: the chosen folder (Settings › output folder) or Documents/NexUtility Output/<sub>.
public enum MediaFiles {
    public static func folder(_ sub: String) -> URL {
        NexPaths.defaultOutputFolder.appendingPathComponent(sub, isDirectory: true)
    }

    /// "Holiday.mov" + suffix "compressed" + ext "mp4" → "Holiday compressed.mp4"
    public static func fileName(for source: URL, suffix: String, ext: String) -> String {
        let base = source.deletingPathExtension().lastPathComponent
        let clean = base.isEmpty ? "Media" : base
        return suffix.isEmpty ? "\(clean).\(ext)" : "\(clean) \(suffix).\(ext)"
    }
}
