import Foundation
import Darwin
import os

// Low-level readers for the live monitor and System Info. Everything here is UI-free and cheap enough to
// call once a second. The math on top of the raw counters lives in pure functions so tests can feed it
// fixed numbers (see NexDeviceTests).

// MARK: - CPU

/// Raw tick counters of one CPU core (they only ever grow, and wrap at 2^32).
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32
    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
}

public enum CPUStats {
    /// Per-core tick counters from the kernel (host_processor_info). nil if the call is refused.
    public static func perCoreTicks() -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard kr == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        var out: [CPUTicks] = []
        out.reserveCapacity(Int(cpuCount))
        for core in 0..<Int(cpuCount) {
            let base = stride * core
            func value(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(state)]) }
            out.append(CPUTicks(user: value(CPU_STATE_USER), system: value(CPU_STATE_SYSTEM),
                                idle: value(CPU_STATE_IDLE), nice: value(CPU_STATE_NICE)))
        }
        return out
    }

    /// Busy share (0...1) of one core between two readings. Handles counter wrap.
    public static func usage(from a: CPUTicks, to b: CPUTicks) -> Double {
        let user = Double(b.user &- a.user)
        let system = Double(b.system &- a.system)
        let nice = Double(b.nice &- a.nice)
        let idle = Double(b.idle &- a.idle)
        let total = user + system + nice + idle
        guard total > 0 else { return 0 }
        return min(max((user + system + nice) / total, 0), 1)
    }

    /// Per-core and total busy share. Cores missing in either reading are skipped.
    public static func usage(from a: [CPUTicks], to b: [CPUTicks]) -> (total: Double, cores: [Double]) {
        let n = min(a.count, b.count)
        guard n > 0 else { return (0, []) }
        let cores = (0..<n).map { usage(from: a[$0], to: b[$0]) }
        return (cores.reduce(0, +) / Double(n), cores)
    }

    /// Share of CPU time this app used between two readings (all threads), 0...cores.
    public static func appCPUTime() -> TimeInterval {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

// MARK: - Memory

public struct MemorySnapshot: Equatable, Sendable {
    public var total: UInt64
    public var free: UInt64
    public var active: UInt64
    public var inactive: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    /// What this app uses (phys_footprint, the number iOS's memory limit is checked against).
    public var appFootprint: UInt64
    /// How much more this app may allocate before iOS ends it (os_proc_available_memory).
    public var appAvailable: UInt64

    public init(total: UInt64, free: UInt64, active: UInt64, inactive: UInt64, wired: UInt64, compressed: UInt64,
                appFootprint: UInt64, appAvailable: UInt64) {
        self.total = total; self.free = free; self.active = active; self.inactive = inactive
        self.wired = wired; self.compressed = compressed; self.appFootprint = appFootprint; self.appAvailable = appAvailable
    }

    /// Memory in use by the system and apps: active + wired + compressed. Inactive pages are reclaimable
    /// cache, so they count as available (the same split Activity Monitor uses).
    public var used: UInt64 { min(active + wired + compressed, total) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    /// 0...1 pressure estimate from the free + reclaimable share.
    public var pressure: Double {
        guard total > 0 else { return 0 }
        let available = Double(free + inactive)
        return min(max(1 - available / Double(total), 0), 1)
    }
}

public enum MemoryStats {
    public static func snapshot() -> MemorySnapshot {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize == 0 ? 16_384 : pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        var snap = MemorySnapshot(total: total, free: 0, active: 0, inactive: 0, wired: 0, compressed: 0,
                                  appFootprint: appFootprint(), appAvailable: UInt64(os_proc_available_memory()))
        if kr == KERN_SUCCESS {
            snap.free = UInt64(stats.free_count) * page
            snap.active = UInt64(stats.active_count) * page
            snap.inactive = UInt64(stats.inactive_count) * page
            snap.wired = UInt64(stats.wire_count) * page
            snap.compressed = UInt64(stats.compressor_page_count) * page
        }
        return snap
    }

    public static func appFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    /// Marketing RAM size: physicalMemory rounded up to a whole GB (iOS reserves a little, so 12 GB reads 11.x).
    public static func marketingGB(_ bytes: UInt64) -> Int {
        let gb = Double(bytes) / 1_073_741_824
        return Int(gb.rounded(.up))
    }
}

// MARK: - Network

public enum InterfaceKind: String, Sendable, CaseIterable {
    case wifi, cellular, wired, vpn, hotspot, awdl, other

    public var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .cellular: "Cellular"
        case .wired: "Wired / USB"
        case .vpn: "VPN"
        case .hotspot: "Hotspot"
        case .awdl: "AirDrop / Continuity"
        case .other: "Other"
        }
    }

    /// Guesses the kind from the BSD name iOS uses.
    public static func of(_ name: String) -> InterfaceKind? {
        if name == "lo0" { return nil }
        if name == "en0" { return .wifi }
        if name.hasPrefix("en") { return .wired }
        if name.hasPrefix("pdp_ip") { return .cellular }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") { return .vpn }
        if name.hasPrefix("bridge") || name.hasPrefix("ap") { return .hotspot }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") { return .awdl }
        return .other
    }
}

/// Byte counters of one interface. iOS keeps them as 32-bit values, so they wrap every 4 GiB
/// and reset at boot; only deltas between close readings are meaningful.
public struct InterfaceCounters: Equatable, Sendable {
    public var name: String
    public var received: UInt32
    public var sent: UInt32
    public init(name: String, received: UInt32, sent: UInt32) { self.name = name; self.received = received; self.sent = sent }
}

public struct Throughput: Equatable, Sendable {
    public var receivedPerSecond: Double
    public var sentPerSecond: Double
    public var receivedBytes: UInt64
    public var sentBytes: UInt64
    public static let zero = Throughput(receivedPerSecond: 0, sentPerSecond: 0, receivedBytes: 0, sentBytes: 0)
    public init(receivedPerSecond: Double, sentPerSecond: Double, receivedBytes: UInt64, sentBytes: UInt64) {
        self.receivedPerSecond = receivedPerSecond; self.sentPerSecond = sentPerSecond
        self.receivedBytes = receivedBytes; self.sentBytes = sentBytes
    }
}

public enum NetworkStats {
    public static func counters() -> [InterfaceCounters] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var byName: [String: InterfaceCounters] = [:]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let raw = ifa.ifa_data else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            let name = String(cString: ifa.ifa_name)
            byName[name] = InterfaceCounters(name: name, received: data.ifi_ibytes, sent: data.ifi_obytes)
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    /// Throughput per interface kind between two readings `seconds` apart. Wrap-safe; an interface that
    /// appeared or vanished in between is ignored for this step.
    public static func throughput(from a: [InterfaceCounters], to b: [InterfaceCounters], seconds: Double) -> [InterfaceKind: Throughput] {
        guard seconds > 0 else { return [:] }
        let old = Dictionary(a.map { ($0.name, $0) }, uniquingKeysWith: { x, _ in x })
        var out: [InterfaceKind: Throughput] = [:]
        for new in b {
            guard let kind = InterfaceKind.of(new.name), let prev = old[new.name] else { continue }
            let rx = UInt64(new.received &- prev.received)
            let tx = UInt64(new.sent &- prev.sent)
            var t = out[kind] ?? .zero
            t.receivedBytes += rx
            t.sentBytes += tx
            t.receivedPerSecond = Double(t.receivedBytes) / seconds
            t.sentPerSecond = Double(t.sentBytes) / seconds
            out[kind] = t
        }
        return out
    }
}

// MARK: - Storage

public struct StorageSnapshot: Equatable, Sendable {
    public var total: Int64
    /// Free space iOS would make available for important work (includes purgeable caches).
    public var availableImportant: Int64
    /// Free space right now without purging anything.
    public var availableNow: Int64
    public var used: Int64 { max(total - availableImportant, 0) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    public init(total: Int64, availableImportant: Int64, availableNow: Int64) {
        self.total = total; self.availableImportant = availableImportant; self.availableNow = availableNow
    }

    /// Marketing capacity: the next standard size above the formatted total (a 1 TB phone reports ~994 GB).
    public var marketingSize: String {
        let gb = Double(total) / 1_000_000_000
        for size in [16.0, 32, 64, 128, 256, 512, 1000, 2000, 4000, 8000] where gb <= size * 1.0001 {
            return size >= 1000 ? "\(Int(size / 1000)) TB" : "\(Int(size)) GB"
        }
        return ByteCount.string(total)
    }
}

public enum StorageStats {
    public static func snapshot() -> StorageSnapshot? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                        .volumeAvailableCapacityForImportantUsageKey,
                                                        .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity else { return nil }
        let now = Int64(v.volumeAvailableCapacity ?? 0)
        let important = v.volumeAvailableCapacityForImportantUsage ?? now
        return StorageSnapshot(total: Int64(total), availableImportant: important, availableNow: now)
    }
}

// MARK: - sysctl, uptime

public enum Sysctl {
    public static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    public static func int(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == MemoryLayout<Int32>.size { return Int(Int32(truncatingIfNeeded: value)) }
        return Int(value)
    }

    public static var bootTime: Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0, tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    /// Time since boot including sleep (kern.boottime), else the monotonic uptime (which pauses in sleep).
    public static func uptime(now: Date = Date()) -> TimeInterval {
        if let boot = bootTime { return max(now.timeIntervalSince(boot), 0) }
        return ProcessInfo.processInfo.systemUptime
    }
}

// MARK: - Formatting

public enum ByteCount {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    public static func string(_ bytes: UInt64) -> String { string(Int64(clamping: bytes)) }

    /// "12.3 MB/s" for a byte rate.
    public static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 KB/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    /// "48.2 Mbit/s" for a byte rate (network people think in bits).
    public static func bitRate(_ bytesPerSecond: Double) -> String {
        let bits = max(bytesPerSecond, 0) * 8
        switch bits {
        case ..<1_000: return String(format: "%.0f bit/s", bits)
        case ..<1_000_000: return String(format: "%.1f kbit/s", bits / 1_000)
        case ..<1_000_000_000: return String(format: "%.1f Mbit/s", bits / 1_000_000)
        default: return String(format: "%.2f Gbit/s", bits / 1_000_000_000)
        }
    }
}

public enum DurationText {
    /// "3 d 4 h 12 min", "4 h 2 min", "12 min 5 s".
    public static func long(_ seconds: TimeInterval) -> String {
        let s = Int(max(seconds, 0))
        let d = s / 86_400, h = (s % 86_400) / 3_600, m = (s % 3_600) / 60, sec = s % 60
        if d > 0 { return "\(d) d \(h) h \(m) min" }
        if h > 0 { return "\(h) h \(m) min" }
        if m > 0 { return "\(m) min \(sec) s" }
        return "\(sec) s"
    }

    /// "01:02:03" or "02:03".
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(max(seconds, 0))
        let h = s / 3_600, m = (s % 3_600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
}
