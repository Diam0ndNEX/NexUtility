import Foundation
import Observation
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// Progress a running job reports. `fraction` nil = indeterminate.
public struct JobProgress: Sendable, Equatable {
    public var fraction: Double?
    public var message: String
    public init(fraction: Double? = nil, message: String = "") { self.fraction = fraction; self.message = message }
}

/// Handed to an operation while it runs: its private temp folder, progress reporting and cancellation.
public struct JobContext: Sendable {
    /// Private scratch folder; deleted when the job ends. Write results here first, then `commit` them.
    public let workspace: URL
    private let reporter: @Sendable (JobProgress) -> Void

    public init(workspace: URL, reporter: @escaping @Sendable (JobProgress) -> Void) {
        self.workspace = workspace
        self.reporter = reporter
    }

    public func report(_ fraction: Double?, _ message: String = "") {
        reporter(JobProgress(fraction: fraction.map { min(max($0, 0), 1) }, message: message))
    }

    /// Throws CancellationError when the user cancelled. Call it in loops.
    public func checkCancellation() throws { try Task.checkCancellation() }

    /// Moves a finished file from the workspace into `folder` (atomic rename; never overwrites:
    /// a clash gets " 2", " 3"... unless `replace` is true). Returns the final URL.
    @discardableResult
    public func commit(_ file: URL, to folder: URL, name: String? = nil, replace: Bool = false) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileName = name ?? file.lastPathComponent
        let dest = replace ? folder.appendingPathComponent(fileName) : NexPaths.uniqueURL(in: folder, fileName: fileName)
        if replace, fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: file)
            return dest
        }
        try fm.moveItem(at: file, to: dest)
        return dest
    }
}

/// One tool action. Options are Codable so they can be saved as presets, synced and replayed.
public protocol ToolOperation: Sendable {
    associatedtype Options: Codable & Sendable
    associatedtype Output: Sendable
    /// The tool id this operation belongs to (history groups by it).
    var toolID: String { get }
    func run(options: Options, context: JobContext) async throws -> Output
}

/// What a finished job tells History.
public struct JobSummary: Sendable {
    public var text: String
    public var outputs: [URL]
    public init(_ text: String, outputs: [URL] = []) { self.text = text; self.outputs = outputs }
}

/// A job as the UI sees it.
@MainActor
@Observable
public final class Job: Identifiable {
    public enum State: Equatable {
        case running
        case succeeded(String)
        case failed(String)
        case cancelled
        public var isFinished: Bool { self != .running }
    }
    public let id = UUID()
    public let toolID: String
    public let title: String
    public let startedAt = Date()
    public internal(set) var progress = JobProgress()
    public internal(set) var state: State = .running
    @ObservationIgnored var cancelHandler: (@Sendable () -> Void)?

    init(toolID: String, title: String) { self.toolID = toolID; self.title = title }

    public func cancel() { cancelHandler?() }
}

public struct JobFailure: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Runs operations: workspace, progress, cancel, history. Shared by the app, Shortcuts and the web server.
@MainActor
@Observable
public final class JobRunner {
    public static let shared = JobRunner()

    /// Running jobs plus the most recent finished ones (the progress bar shows these).
    public private(set) var jobs: [Job] = []
    public var activeJobs: [Job] { jobs.filter { $0.state == .running } }
    @ObservationIgnored public var history: LibraryStores?
    /// Called when a job ends (haptics, notifications).
    @ObservationIgnored public var onFinish: ((Job) -> Void)?

    public init(history: LibraryStores? = nil) { self.history = history }

    /// Runs `operation` and records it in History. Throws the operation's error (CancellationError when cancelled).
    /// - Parameter background: true for long jobs (video, big archives): the job keeps running when the app
    ///   leaves the screen, shown by iOS as a Live Activity with progress (BGContinuedProcessingTask; falls back
    ///   to a short background-task grace period when the system refuses).
    public func run<Op: ToolOperation>(
        _ operation: Op,
        options: Op.Options,
        title: String,
        background: Bool = false,
        summary: @escaping @Sendable (Op.Output) -> JobSummary
    ) async throws -> Op.Output {
        let job = Job(toolID: operation.toolID, title: title)
        jobs.insert(job, at: 0)
        if jobs.count > 20 { jobs.removeLast(jobs.count - 20) }
        let workspace = NexPaths.jobsTemp.appendingPathComponent(job.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let keeper = background ? BackgroundKeeper(job: job, title: title) : nil
        let context = JobContext(workspace: workspace) { [weak job] p in
            Task { @MainActor in
                job?.progress = p
                keeper?.update(p)
            }
        }
        let optionsJSON = (try? NexJSON.encoder.encode(options)).map { String(decoding: $0, as: UTF8.self) }

        let task = Task.detached(priority: .userInitiated) { () throws -> Op.Output in
            try await operation.run(options: options, context: context)
        }
        job.cancelHandler = { task.cancel() }
        // Cancelling the caller's task cancels the work too.
        let result: Result<Op.Output, Error> = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        job.cancelHandler = nil
        keeper?.finish(success: (try? result.get()) != nil)
        try? FileManager.default.removeItem(at: workspace)
        let duration = Date().timeIntervalSince(job.startedAt)

        switch result {
        case .success(let output):
            let s = summary(output)
            job.state = .succeeded(s.text)
            job.progress = JobProgress(fraction: 1, message: s.text)
            history?.history.upsert(HistoryRecord(toolID: job.toolID, title: title, summary: s.text, status: .succeeded,
                                                  startedAt: job.startedAt, duration: duration, optionsJSON: optionsJSON,
                                                  outputs: s.outputs.map(NexPaths.displayPath)))
            onFinish?(job)
            return output
        case .failure(let error):
            let cancelled = error is CancellationError
            let message = cancelled ? "Cancelled" : error.localizedDescription
            job.state = cancelled ? .cancelled : .failed(message)
            history?.history.upsert(HistoryRecord(toolID: job.toolID, title: title, summary: message,
                                                  status: cancelled ? .cancelled : .failed,
                                                  startedAt: job.startedAt, duration: duration, optionsJSON: optionsJSON))
            onFinish?(job)
            throw error
        }
    }

    public func clearFinished() { jobs.removeAll { $0.state.isFinished } }
}

/// Keeps one job alive in the background (see `JobRunner.run(background:)`).
@MainActor
final class BackgroundKeeper {
    private weak var job: Job?
    #if os(iOS)
    private var task: BGContinuedProcessingTask?
    private var fallbackID: UIBackgroundTaskIdentifier = .invalid
    private var finished = false
    #endif

    /// Identifier prefix; Info.plist BGTaskSchedulerPermittedIdentifiers holds "<bundle id>.job.*".
    nonisolated static var prefix: String { (Bundle.main.bundleIdentifier ?? "com.nexutility.app") + ".job." }

    init(job: Job, title: String) {
        self.job = job
        #if os(iOS)
        let id = Self.prefix + job.id.uuidString
        // Apple's supported pattern: register a handler for the exact identifier right before submitting.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] bgTask in
            MainActor.assumeIsolated {
                guard let self, let t = bgTask as? BGContinuedProcessingTask else { bgTask.setTaskCompleted(success: false); return }
                if self.finished { t.setTaskCompleted(success: true); return }
                self.task = t
                t.progress.totalUnitCount = 1000
                t.expirationHandler = { [weak self] in Task { @MainActor in self?.job?.cancel() } }
                if let p = self.job?.progress { self.update(p) }
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Starting…")
        request.strategy = .fail
        do {
            guard registered else { throw JobFailure("register failed") }
            try BGTaskScheduler.shared.submit(request)
        } catch {
            NexLog.info("jobs", "continued processing unavailable (\(error.localizedDescription)); using a background grace period")
            fallbackID = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
                Task { @MainActor in self?.endFallback() }
            }
        }
        #endif
    }

    func update(_ p: JobProgress) {
        #if os(iOS)
        guard let task else { return }
        if let f = p.fraction { task.progress.completedUnitCount = Int64(f * 1000) }
        if !p.message.isEmpty { task.updateTitle(task.title, subtitle: p.message) }
        #endif
    }

    func finish(success: Bool) {
        #if os(iOS)
        finished = true
        task?.setTaskCompleted(success: success)
        task = nil
        endFallback()
        #endif
    }

    #if os(iOS)
    private func endFallback() {
        if fallbackID != .invalid {
            UIApplication.shared.endBackgroundTask(fallbackID)
            fallbackID = .invalid
        }
    }
    #endif
}
