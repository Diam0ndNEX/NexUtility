import Foundation
import CoreML
import CryptoKit
import Observation
import NexCore

/// Optional Core ML models, downloaded on demand into Application Support (not bundled, to keep the app small).
public enum EnhanceModel: String, CaseIterable, Sendable, Identifiable {
    case upscaler, colorizer
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .upscaler: "Real-ESRGAN 4× upscaler"
        case .colorizer: "DDColor colorizer"
        }
    }
    public var licence: String {
        switch self {
        case .upscaler: "BSD-3-Clause, Real-ESRGAN by Xintao Wang et al."
        case .colorizer: "Apache-2.0, DDColor by Xiaoyang Kang et al."
        }
    }
    /// Core ML conversions published on Hugging Face (coreml-zoo).
    var url: URL {
        switch self {
        case .upscaler: URL(string: "https://huggingface.co/mlboydaisuke/coreml-zoo/resolve/main/realesrgan/RealESRGAN_x4.mlpackage.zip")!
        case .colorizer: URL(string: "https://huggingface.co/mlboydaisuke/coreml-zoo/resolve/main/ddcolor/DDColor_Tiny.mlpackage.zip")!
        }
    }
    var sha256: String {
        switch self {
        case .upscaler: "5fd9d7ea7e6187ffb53a1125d5b20f3e76503e89f994aebf189d965977afdda5"
        case .colorizer: "bfecea37d66005f602efe13978360b8e4707923234c3d1d00beeb4e36cb1b02c"
        }
    }
    public var downloadSize: Int64 {
        switch self {
        case .upscaler: 62_076_106
        case .colorizer: 212_344_570
        }
    }
    var compiledName: String { "\(rawValue).mlmodelc" }
}

/// Download, verify, unpack, compile and load the optional models.
@MainActor
@Observable
public final class ModelStore {
    public static let shared = ModelStore()

    public enum State: Equatable {
        case missing
        case downloading(Double)
        case preparing
        case ready
        case failed(String)
    }

    public private(set) var states: [EnhanceModel: State] = [:]
    @ObservationIgnored private var tasks: [EnhanceModel: Task<Void, Never>] = [:]

    nonisolated static var folder: URL { NexPaths.appSupport.appendingPathComponent("Models", isDirectory: true) }
    nonisolated static func compiledURL(_ m: EnhanceModel) -> URL { folder.appendingPathComponent(m.compiledName, isDirectory: true) }
    nonisolated public static func isInstalled(_ m: EnhanceModel) -> Bool { FileManager.default.fileExists(atPath: compiledURL(m).path) }

    public init() {
        for m in EnhanceModel.allCases { states[m] = Self.isInstalled(m) ? .ready : .missing }
    }

    public func state(_ m: EnhanceModel) -> State { states[m] ?? .missing }

    public func download(_ m: EnhanceModel) {
        guard tasks[m] == nil else { return }
        states[m] = .downloading(0)
        tasks[m] = Task {
            do {
                let zip = try await ModelDownloader.download(m.url) { [weak self] p in
                    Task { @MainActor in self?.states[m] = .downloading(p) }
                }
                states[m] = .preparing
                try await Task.detached(priority: .userInitiated) { try await Self.install(zip, model: m) }.value
                states[m] = .ready
            } catch is CancellationError {
                states[m] = .missing
            } catch {
                states[m] = .failed(error.localizedDescription)
            }
            tasks[m] = nil
        }
    }

    public func cancel(_ m: EnhanceModel) { tasks[m]?.cancel() }

    public func delete(_ m: EnhanceModel) {
        try? FileManager.default.removeItem(at: Self.compiledURL(m))
        ModelCache.shared.drop(m)
        states[m] = .missing
    }

    nonisolated static func install(_ zip: URL, model m: EnhanceModel) async throws {
        defer { try? FileManager.default.removeItem(at: zip) }
        guard try sha256(of: zip) == m.sha256 else { throw JobFailure("The download was damaged (checksum mismatch). Try again.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try ZipExtract.extract(zip, to: work)
        guard let package = findPackage(in: work) else { throw JobFailure("The model archive has no .mlpackage.") }
        let compiled = try await MLModel.compileModel(at: package)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = compiledURL(m)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: compiled, to: dest)
        // Models are re-downloadable: keep them out of iCloud backups.
        var url = dest
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    nonisolated static func findPackage(in folder: URL) -> URL? {
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = e?.nextObject() as? URL {
            if url.pathExtension == "mlpackage" || url.pathExtension == "mlmodel" { return url }
        }
        return nil
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try autoreleasepool(invoking: { try h.read(upToCount: 4 << 20) }), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Loaded models, kept while the app runs.
final class ModelCache: @unchecked Sendable {
    static let shared = ModelCache()
    private var models: [EnhanceModel: MLModel] = [:]
    private let lock = NSLock()

    func model(_ m: EnhanceModel, cpuOnly: Bool = false) throws -> MLModel {
        lock.lock(); defer { lock.unlock() }
        if !cpuOnly, let cached = models[m] { return cached }
        guard ModelStore.isInstalled(m) else { throw JobFailure("Download the \(m.title) first (Options › AI models).") }
        let config = MLModelConfiguration()
        config.computeUnits = cpuOnly ? .cpuAndGPU : .all
        let model = try MLModel(contentsOf: ModelStore.compiledURL(m), configuration: config)
        if !cpuOnly { models[m] = model }
        return model
    }

    func drop(_ m: EnhanceModel) { lock.lock(); models[m] = nil; lock.unlock() }
}

/// URLSession download with progress.
final class ModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private let progress: @Sendable (Double) -> Void
    private var lastReport = Date.distantPast

    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = ModelDownloader(progress: progress)
        let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                d.continuation = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, Date().timeIntervalSince(lastReport) > 0.2 else { return }
        lastReport = Date()
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is deleted when this returns: move it now.
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString).zip")
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            continuation?.resume(throwing: JobFailure("Download failed (HTTP \(http.statusCode)).")); continuation = nil
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch { continuation?.resume(throwing: error) }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let cancelled = (error as? URLError)?.code == .cancelled
        continuation?.resume(throwing: cancelled ? CancellationError() : error)
        continuation = nil
    }
}
