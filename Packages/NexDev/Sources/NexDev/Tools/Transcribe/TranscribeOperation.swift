import Foundation
import AVFoundation
import Speech
import NexCore

public enum SubtitleFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case txt, srt, vtt
    public var id: String { rawValue }
    public var title: String { rawValue.uppercased() }
}

public struct TranscriptSegment: Sendable, Equatable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
}

public enum SubtitleWriter {
    public static func render(_ segs: [TranscriptSegment], as format: SubtitleFormat) -> String {
        switch format {
        case .txt: return segs.map(\.text).joined(separator: " ")
        case .srt:
            return segs.enumerated().map { i, s in "\(i + 1)\n\(stamp(s.start, ",")) --> \(stamp(s.end, ","))\n\(s.text)\n" }.joined(separator: "\n")
        case .vtt:
            return "WEBVTT\n\n" + segs.map { s in "\(stamp(s.start, ".")) --> \(stamp(s.end, "."))\n\(s.text)\n" }.joined(separator: "\n")
        }
    }

    static func stamp(_ t: TimeInterval, _ sep: String) -> String {
        let ms = Int((t * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, sep, ms % 1000)
    }

    /// Groups word timings into subtitle lines of at most `maxChars` and `maxDuration` seconds, breaking at pauses.
    public static func group(words: [(String, TimeInterval, TimeInterval)], maxChars: Int = 42, maxDuration: TimeInterval = 6) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var cur: [String] = []
        var start: TimeInterval = 0, end: TimeInterval = 0
        for (w, s, e) in words {
            let pause = !cur.isEmpty && s - end > 0.8
            let wouldBe = (cur + [w]).joined(separator: " ")
            if !cur.isEmpty && (wouldBe.count > maxChars || e - start > maxDuration || pause) {
                out.append(TranscriptSegment(start: start, end: end, text: cur.joined(separator: " ")))
                cur = []
            }
            if cur.isEmpty { start = s }
            cur.append(w); end = e
        }
        if !cur.isEmpty { out.append(TranscriptSegment(start: start, end: end, text: cur.joined(separator: " "))) }
        return out
    }
}

/// Transcribes an audio or video file on the device with the Speech framework.
public struct TranscribeOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var localeID: String
        public var onDeviceOnly = true
        public init(localeID: String = Locale.current.identifier, onDeviceOnly: Bool = true) {
            self.localeID = localeID; self.onDeviceOnly = onDeviceOnly
        }
    }

    public let url: URL
    public var toolID: String { TranscribeTool.id }
    public init(url: URL) { self.url = url }

    public func run(options: Options, context: JobContext) async throws -> [TranscriptSegment] {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: options.localeID)) else {
            throw JobFailure("Speech recognition doesn't support this language.")
        }
        if options.onDeviceOnly && !recognizer.supportsOnDeviceRecognition {
            throw JobFailure("On-device recognition isn't available for \(Locale.current.localizedString(forIdentifier: options.localeID) ?? options.localeID). Download the language in Settings › General › Keyboard › Dictation, or allow Apple's servers in Options.")
        }
        // Copy into the workspace; video gets its audio track extracted first.
        let local = try SecurityScoped.access(url) { () -> URL in
            let dest = context.workspace.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        }
        context.report(nil, "Preparing audio")
        let audio = try await Self.audioFile(for: local, workspace: context.workspace)
        let duration = try await AVURLAsset(url: audio).load(.duration).seconds
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = options.onDeviceOnly
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[TranscriptSegment], Error>) in
                var done = false
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if done { return }
                    if let result {
                        if let last = result.bestTranscription.segments.last, duration > 0 {
                            context.report(min(0.99, (last.timestamp + last.duration) / duration), "Transcribing")
                        }
                        if result.isFinal {
                            done = true
                            let words = result.bestTranscription.segments.map { ($0.substring, $0.timestamp, $0.timestamp + $0.duration) }
                            cont.resume(returning: SubtitleWriter.group(words: words))
                        }
                    } else if let error {
                        done = true
                        let ns = error as NSError
                        if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 203) {
                            cont.resume(throwing: JobFailure("No speech was found in this file."))
                        } else {
                            cont.resume(throwing: JobFailure("Transcription failed: \(error.localizedDescription)"))
                        }
                    }
                }
                TranscribeTaskBox.current = task
            }
        } onCancel: {
            TranscribeTaskBox.current?.cancel()
        }
    }

    static func audioFile(for url: URL, workspace: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard !videoTracks.isEmpty else { return url }
        let out = workspace.appendingPathComponent("audio.m4a")
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw JobFailure("Couldn't read the audio of this video.")
        }
        try await export.export(to: out, as: .m4a)
        return out
    }
}

/// Holds the running recognition task so cancel can reach it.
enum TranscribeTaskBox {
    nonisolated(unsafe) static var current: SFSpeechRecognitionTask?
}
