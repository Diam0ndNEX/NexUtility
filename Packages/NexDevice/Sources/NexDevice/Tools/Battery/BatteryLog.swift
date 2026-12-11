import Foundation
import Observation
import NexCore
#if canImport(UIKit)
import UIKit
#endif

public struct BatterySample: Codable, Equatable, Sendable {
    public var date: Date
    public var level: Double      // 0...1
    public var charging: Bool
    public init(date: Date, level: Double, charging: Bool) { self.date = date; self.level = level; self.charging = charging }
}

/// Estimates from the app's own battery log. iOS gives apps only the level in 1 % steps and the charging
/// state, so all rates are % per time, never watts.
public enum BatteryAnalysis {
    public struct Rates: Equatable, Sendable {
        /// Percentage points per minute while charging (positive).
        public var chargePerMinute: Double?
        /// Percentage points per hour while on battery (positive = draining).
        public var drainPerHour: Double?
    }

    /// Rates from consecutive pairs of samples in the same state, at most `maxGap` apart (gaps mean the app wasn't running).
    public static func rates(_ samples: [BatterySample], maxGap: TimeInterval = 20 * 60, since: Date? = nil) -> Rates {
        let s = samples.filter { since == nil || $0.date >= since! }.sorted { $0.date < $1.date }
        var chargeDelta = 0.0, chargeTime = 0.0, drainDelta = 0.0, drainTime = 0.0
        for (a, b) in zip(s, s.dropFirst()) {
            let dt = b.date.timeIntervalSince(a.date)
            guard dt > 0, dt <= maxGap, a.charging == b.charging else { continue }
            let dl = (b.level - a.level) * 100
            if a.charging {
                if a.level < 0.995 { chargeDelta += dl; chargeTime += dt }
            } else {
                drainDelta += -dl; drainTime += dt
            }
        }
        return Rates(chargePerMinute: chargeTime >= 120 && chargeDelta > 0 ? chargeDelta / (chargeTime / 60) : nil,
                     drainPerHour: drainTime >= 600 ? max(drainDelta, 0) / (drainTime / 3600) : nil)
    }

    /// Minutes until full at a charge rate (iOS slows charging past 80 %, so the last 20 % counts double).
    public static func minutesToFull(level: Double, chargePerMinute: Double) -> Double? {
        guard chargePerMinute > 0, level < 1 else { return nil }
        let pct = (level * 1000).rounded() / 10
        let fast = max(min(80, 100) - pct, 0)
        let slow = 100 - max(pct, 80)
        return fast / chargePerMinute + slow / (chargePerMinute / 2)
    }

    /// Hours left on battery at a drain rate.
    public static func hoursLeft(level: Double, drainPerHour: Double) -> Double? {
        guard drainPerHour > 0.05 else { return nil }
        return level * 100 / drainPerHour
    }
}

/// Records the battery level while NexUtility runs (each level change and each time the app opens).
@MainActor
@Observable
public final class BatteryLogger {
    public static let shared = BatteryLogger(url: NexPaths.appSupport.appendingPathComponent("Device/battery-log.json"))
    public static let limit = 10_000

    public private(set) var samples: [BatterySample] = []
    @ObservationIgnored private let url: URL?
    @ObservationIgnored private var installed = false
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []

    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let list = try? NexJSON.decoder.decode([BatterySample].self, from: data) {
            samples = list
        }
    }

    /// Starts listening for battery changes. Safe to call more than once.
    public func install() {
        #if canImport(UIKit)
        guard !installed else { return }
        installed = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        let nc = NotificationCenter.default
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification,
                     UIApplication.didBecomeActiveNotification] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.record() }
            })
        }
        record()
        #endif
    }

    public func record(now: Date = Date()) {
        #if canImport(UIKit)
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return }
        let state = UIDevice.current.batteryState
        add(BatterySample(date: now, level: Double(level), charging: state == .charging || state == .full))
        #endif
    }

    public func add(_ s: BatterySample) {
        if let last = samples.last, last.level == s.level, last.charging == s.charging, s.date.timeIntervalSince(last.date) < 60 { return }
        samples.append(s)
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
        save()
    }

    public func clear() {
        samples.removeAll()
        save()
    }

    public func csv() -> String {
        let iso = ISO8601DateFormatter()
        return "time,level_percent,charging\n" + samples.map { "\(iso.string(from: $0.date)),\(Int(($0.level * 100).rounded())),\($0.charging ? 1 : 0)" }.joined(separator: "\n") + "\n"
    }

    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? NexJSON.encoder.encode(samples).write(to: url, options: .atomic)
    }
}
