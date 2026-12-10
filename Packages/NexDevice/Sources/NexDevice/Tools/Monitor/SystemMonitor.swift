import Foundation
import Observation
import NexCore
#if canImport(UIKit)
import UIKit
#endif

/// One reading of the live monitor.
public struct MonitorSample: Equatable, Sendable {
    public var date: Date
    public var cpu: Double              // 0...1, all cores
    public var cores: [Double]          // 0...1 per core
    public var appCPU: Double           // 0...1 of one core, this app
    public var memoryUsed: UInt64
    public var memoryFraction: Double
    public var appMemory: UInt64
    public var received: Double         // bytes/s, all interfaces
    public var sent: Double
    public var wifi: Throughput
    public var cellular: Throughput
    public var battery: Double?         // 0...1, nil when unknown
    public var charging: Bool
    public var thermal: Int             // 0 nominal ... 3 critical

    public init(date: Date, cpu: Double, cores: [Double], appCPU: Double, memoryUsed: UInt64, memoryFraction: Double,
                appMemory: UInt64, received: Double, sent: Double, wifi: Throughput, cellular: Throughput,
                battery: Double?, charging: Bool, thermal: Int) {
        self.date = date; self.cpu = cpu; self.cores = cores; self.appCPU = appCPU; self.memoryUsed = memoryUsed
        self.memoryFraction = memoryFraction; self.appMemory = appMemory; self.received = received; self.sent = sent
        self.wifi = wifi; self.cellular = cellular; self.battery = battery; self.charging = charging; self.thermal = thermal
    }
}

/// CSV of a monitor session (Export).
public enum MonitorCSV {
    public static let header = "time,cpu_percent,app_cpu_percent,memory_used_mb,memory_percent,app_memory_mb,download_kbps,upload_kbps,wifi_down_kbps,wifi_up_kbps,cell_down_kbps,cell_up_kbps,battery_percent,charging,thermal_state"

    public static func make(_ samples: [MonitorSample]) -> String {
        let iso = ISO8601DateFormatter()
        var lines = [header]
        lines.reserveCapacity(samples.count + 1)
        func f(_ v: Double, _ d: Int = 1) -> String { String(format: "%.\(d)f", v) }
        func kbit(_ bytesPerSecond: Double) -> String { f(bytesPerSecond * 8 / 1000) }
        for s in samples {
            let thermal = ["nominal", "fair", "serious", "critical"][min(max(s.thermal, 0), 3)]
            lines.append([
                iso.string(from: s.date),
                f(s.cpu * 100), f(s.appCPU * 100),
                f(Double(s.memoryUsed) / 1_048_576, 0), f(s.memoryFraction * 100),
                f(Double(s.appMemory) / 1_048_576, 0),
                kbit(s.received), kbit(s.sent),
                kbit(s.wifi.receivedPerSecond), kbit(s.wifi.sentPerSecond),
                kbit(s.cellular.receivedPerSecond), kbit(s.cellular.sentPerSecond),
                s.battery.map { f($0 * 100, 0) } ?? "",
                s.charging ? "1" : "0",
                thermal,
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Samples CPU, memory, network, battery and thermal state once a second while a screen shows it.
/// Shared so the dashboard and the floating monitors read the same numbers.
@MainActor
@Observable
public final class SystemMonitor {
    public static let shared = SystemMonitor()

    public private(set) var samples: [MonitorSample] = []
    public private(set) var storage: StorageSnapshot?
    public private(set) var memory: MemorySnapshot?
    public var paused = false
    /// Keep one hour at one sample per second.
    public let capacity = 3_600
    /// Totals since the monitor started (wrap-safe sums of deltas).
    public private(set) var sessionReceived: UInt64 = 0
    public private(set) var sessionSent: UInt64 = 0
    public private(set) var sessionStart = Date()

    @ObservationIgnored private var users = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastTicks: [CPUTicks]?
    @ObservationIgnored private var lastCounters: [InterfaceCounters]?
    @ObservationIgnored private var lastAppCPU: TimeInterval = 0
    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private var tick = 0

    public init() {}

    public var latest: MonitorSample? { samples.last }

    /// Call from onAppear; pair with `release()` in onDisappear. Sampling stops when nobody watches.
    public func retain() {
        users += 1
        guard loop == nil else { return }
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
        prime()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.sample()
            }
        }
    }

    public func release() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        loop?.cancel()
        loop = nil
    }

    public func reset() {
        samples.removeAll()
        sessionReceived = 0
        sessionSent = 0
        sessionStart = Date()
    }

    private func prime() {
        lastTicks = CPUStats.perCoreTicks()
        lastCounters = NetworkStats.counters()
        lastAppCPU = CPUStats.appCPUTime()
        lastDate = Date()
        storage = StorageStats.snapshot()
        memory = MemoryStats.snapshot()
    }

    private func sample() {
        let now = Date()
        let seconds = lastDate.map { now.timeIntervalSince($0) } ?? 1
        let ticks = CPUStats.perCoreTicks()
        let counters = NetworkStats.counters()
        let appCPUTime = CPUStats.appCPUTime()
        defer {
            lastTicks = ticks
            lastCounters = counters
            lastAppCPU = appCPUTime
            lastDate = now
        }
        tick += 1
        let mem = MemoryStats.snapshot()
        memory = mem
        if tick % 10 == 1 { storage = StorageStats.snapshot() }
        guard !paused else { return }

        var cpu: (Double, [Double]) = (0, [])
        if let a = lastTicks, let b = ticks {
            let u = CPUStats.usage(from: a, to: b)
            cpu = (u.total, u.cores)
        }
        let net = lastCounters.map { NetworkStats.throughput(from: $0, to: counters, seconds: seconds) } ?? [:]
        let all = net.filter { $0.key != .awdl }.values
        let rx = all.reduce(0) { $0 + $1.receivedPerSecond }
        let tx = all.reduce(0) { $0 + $1.sentPerSecond }
        sessionReceived += all.reduce(0) { $0 + $1.receivedBytes }
        sessionSent += all.reduce(0) { $0 + $1.sentBytes }

        var battery: Double?
        var charging = false
        #if canImport(UIKit)
        let level = UIDevice.current.batteryLevel
        battery = level >= 0 ? Double(level) : nil
        charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        #endif

        let s = MonitorSample(
            date: now, cpu: cpu.0, cores: cpu.1,
            appCPU: seconds > 0 ? min(max((appCPUTime - lastAppCPU) / seconds, 0), Double(max(cpu.1.count, 1))) : 0,
            memoryUsed: mem.used, memoryFraction: mem.usedFraction, appMemory: mem.appFootprint,
            received: rx, sent: tx, wifi: net[.wifi] ?? .zero, cellular: net[.cellular] ?? .zero,
            battery: battery, charging: charging,
            thermal: Int(ProcessInfo.processInfo.thermalState.rawValue))
        samples.append(s)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    /// Writes the session as CSV into a temp file for sharing.
    public func exportCSV() throws -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NexUtility Monitor \(f.string(from: Date())).csv")
        try MonitorCSV.make(samples).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
