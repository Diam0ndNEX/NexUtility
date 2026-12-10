import CoreNFC
import Foundation
import Observation
import NexCore

/// Outcome of one hardware test, set by the user (or automatically where a test can judge itself).
public enum TestVerdict: String, Codable, Sendable, CaseIterable {
    case passed, failed, skipped, unavailable

    public var title: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        case .unavailable: "Not available"
        }
    }
    public var symbol: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "arrow.uturn.forward.circle"
        case .unavailable: "minus.circle"
        }
    }
}

public struct TestRecord: Codable, Equatable, Sendable {
    public var verdict: TestVerdict
    public var note: String
    public var date: Date
    public init(verdict: TestVerdict, note: String = "", date: Date = Date()) {
        self.verdict = verdict; self.note = note; self.date = date
    }
}

/// One hardware test as the checkup sees it.
public struct HardwareTestInfo: Identifiable, Equatable, Sendable {
    public let id: String          // tool id, e.g. "device.display"
    public let title: String
    public let symbol: String
    public let inQuick: Bool
    public init(_ id: String, _ title: String, _ symbol: String, quick: Bool) {
        self.id = id; self.title = title; self.symbol = symbol; self.inQuick = quick
    }
}

public enum CheckupMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case quick, full, custom
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// Every test the guided checkup can run, in the order it runs them.
public enum HardwareTests {
    /// Tests this device can run. NFC is left out where the hardware has no reader (every iPad, the Simulator).
    public static var all: [HardwareTestInfo] {
        catalog.filter { $0.id != "device.nfc" || nfcSupported }
    }

    /// True when the device has an NFC reader.
    public static var nfcSupported: Bool { NFCNDEFReaderSession.readingAvailable }

    /// Every test the checkup knows, before filtering by hardware.
    public static let catalog: [HardwareTestInfo] = [
        .init("device.display", "Display", "rectangle.inset.filled", quick: true),
        .init("device.touch", "Touch and Pencil", "hand.tap", quick: true),
        .init("device.speakers", "Speakers and Microphones", "speaker.wave.2", quick: true),
        .init("device.cameras", "Cameras", "camera", quick: true),
        .init("device.buttons", "Volume Buttons", "plusminus", quick: true),
        .init("device.face-id", "Face ID", "faceid", quick: false),
        .init("device.haptics", "Haptics and Vibration", "iphone.radiowaves.left.and.right", quick: false),
        .init("device.sensors", "Motion Sensors", "gyroscope", quick: false),
        .init("device.gps", "GPS", "location", quick: false),
        .init("device.lidar", "LiDAR", "camera.metering.matrix", quick: false),
        .init("device.bluetooth", "Bluetooth", "dot.radiowaves.left.and.right", quick: false),
        .init("device.nfc", "NFC", "wave.3.right", quick: false),
        .init("device.head-tracking", "AirPods Head Tracking", "airpodspro", quick: false),
        .init("device.controllers", "Controllers and Keyboards", "gamecontroller", quick: false),
        .init("device.storage-speed", "Storage Speed", "internaldrive", quick: false),
    ]

    public static func tests(for mode: CheckupMode, custom: Set<String>) -> [HardwareTestInfo] {
        switch mode {
        case .quick: all.filter(\.inQuick)
        case .full: all
        case .custom: all.filter { custom.contains($0.id) }
        }
    }

    public static func info(_ id: String) -> HardwareTestInfo? { all.first { $0.id == id } }
}

/// Saved checkup state: verdicts per test and the run in progress (so an interrupted checkup can resume).
public struct CheckupState: Codable, Equatable, Sendable {
    public var results: [String: TestRecord] = [:]
    public var mode: CheckupMode = .quick
    public var custom: [String] = []
    /// Index of the next test of the current run; nil when no run is in progress.
    public var position: Int?
    public var startedAt: Date?
    public init() {}
}

@MainActor
@Observable
public final class CheckupStore {
    public static let shared = CheckupStore(url: NexPaths.appSupport.appendingPathComponent("Device/checkup.json"))

    public private(set) var state: CheckupState
    @ObservationIgnored private let url: URL?

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let s = try? NexJSON.decoder.decode(CheckupState.self, from: data) {
            state = s
        } else {
            state = CheckupState()
        }
    }

    public var results: [String: TestRecord] { state.results }
    public func record(_ id: String) -> TestRecord? { state.results[id] }

    public func set(_ id: String, _ verdict: TestVerdict, note: String = "") {
        state.results[id] = TestRecord(verdict: verdict, note: note)
        save()
    }

    public func clearResult(_ id: String) {
        state.results[id] = nil
        save()
    }

    public func clearAll() {
        state = CheckupState()
        save()
    }

    // MARK: Runs

    public var runTests: [HardwareTestInfo] { HardwareTests.tests(for: state.mode, custom: Set(state.custom)) }
    public var isRunning: Bool { state.position != nil }

    public func start(mode: CheckupMode, custom: Set<String>) {
        state.mode = mode
        state.custom = HardwareTests.all.map(\.id).filter { custom.contains($0) }
        state.position = 0
        state.startedAt = Date()
        for t in runTests { state.results[t.id] = nil }
        save()
    }

    /// Moves to the next test; ends the run after the last one.
    public func advance() {
        guard let p = state.position else { return }
        state.position = p + 1 < runTests.count ? p + 1 : nil
        save()
    }

    public func move(to index: Int) {
        guard index >= 0, index < runTests.count else { return }
        state.position = index
        save()
    }

    public func finish() {
        state.position = nil
        save()
    }

    private func save() {
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NexJSON.encoder.encode(state).write(to: url, options: .atomic)
        } catch {
            NexLog.error("device", "checkup save failed: \(error.localizedDescription)")
        }
    }
}
