import Foundation
import AVFoundation
import NexCore

public enum FramesMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case single, every, perSecond
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .single: "One frame"
        case .every: "Every N seconds"
        case .perSecond: "N per second"
        }
    }
}

public struct FramesOptions: Codable, Sendable, Equatable {
    public var mode: FramesMode = .every
    /// Single frame time (seconds).
    public var time: Double = 0
    /// Every N seconds / N frames per second.
    public var amount: Double = 1
    public var range: ClipRange?
    public var format: FrameImageFormat = .jpeg
    public var quality: Double = 0.9
    /// 0 = full size, else longest side in pixels.
    public var maxSide: Int = 0
    public init() {}
}

/// Saves video frames as images (exact frames, not the nearest keyframe).
public struct FramesOperation: ToolOperation {
    public let input: URL
    public let toolID: String
    public init(input: URL, toolID: String) { self.input = input; self.toolID = toolID }

    /// Most frames one run may write.
    public static let limit = 3000

    public func run(options: FramesOptions, context: JobContext) async throws -> MediaBatchResult {
        let scoped = input.startAccessingSecurityScopedResource()
        defer { if scoped { input.stopAccessingSecurityScopedResource() } }
        let readable = try await MediaBridge.readable(input, workspace: context.workspace) { context.report($0 * 0.3, "Preparing \(input.lastPathComponent)") }
        let asset = AVURLAsset(url: readable, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let readable = (try? await asset.load(.isReadable)) == true
        let videoTracks = readable ? try await asset.loadTracks(withMediaType: .video) : []
        guard readable, !videoTracks.isEmpty else { throw MediaProbe.unsupported(input) }
        let duration = try await asset.load(.duration).seconds
        let range = (options.range ?? ClipRange(start: 0, end: duration)).clamped(to: duration)
        let times = Self.times(options, range: range, duration: duration)
        guard !times.isEmpty else { throw MediaError("No frames in the chosen part.") }
        guard times.count <= Self.limit else {
            throw MediaError("That would be \(times.count) images. Choose fewer per second or a shorter part (at most \(Self.limit)).")
        }
        let side = CGFloat(options.maxSide)
        let gen = FrameGrabber.generator(for: asset, exact: true, maxSize: options.maxSide > 0 ? CGSize(width: side, height: side) : .zero)
        let base = input.deletingPathExtension().lastPathComponent
        let folder = times.count == 1 ? MediaFiles.folder("Frames")
            : NexPaths.uniqueURL(in: MediaFiles.folder("Frames"), fileName: "\(base) frames")
        var result = MediaBatchResult()
        for (i, t) in times.enumerated() {
            try context.checkCancellation()
            let img = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            let stamp = MediaFormat.duration(t, precise: true).replacingOccurrences(of: ":", with: ".")
            let temp = context.workspace.appendingPathComponent("\(i).\(options.format.fileExtension)")
            try FrameGrabber.write(img, to: temp, format: options.format, quality: options.quality)
            let name = times.count == 1 ? "\(base) \(stamp).\(options.format.fileExtension)"
                : String(format: "%@ %04d (%@).%@", base, i + 1, stamp, options.format.fileExtension)
            result.outputs.append(try context.commit(temp, to: folder, name: name))
            context.report(Double(i + 1) / Double(times.count), "Frame \(i + 1) of \(times.count)")
        }
        if times.count > 1 { result.notes.append("Saved in NexUtility Output › Frames › \(folder.lastPathComponent).") }
        return result
    }

    static func times(_ o: FramesOptions, range: ClipRange, duration: Double) -> [Double] {
        switch o.mode {
        case .single: return [min(max(0, o.time), max(0, duration - 0.001))]
        case .every: return FrameGrabber.times(start: range.start, end: min(range.end, duration - 0.001), interval: max(o.amount, 0.04))
        case .perSecond: return FrameGrabber.times(start: range.start, end: min(range.end, duration - 0.001), interval: 1 / min(max(o.amount, 0.1), 60))
        }
    }
}
