import Foundation

/// What we know about a model from its identifier (iPhone18,2 ...). Apple publishes no API for the marketing
/// name, chip or pixel density, so NexUtility ships this table. Unknown models fall back to the raw identifier.
public struct DeviceModelInfo: Equatable, Sendable {
    public var name: String
    public var chip: String
    /// Screen diagonal in inches.
    public var diagonal: Double
    /// Pixels per inch of the built-in screen.
    public var ppi: Int
    public var hasLiDAR: Bool
    public var hasProMotion: Bool
    public init(_ name: String, _ chip: String, _ diagonal: Double, _ ppi: Int, lidar: Bool = false, proMotion: Bool = false) {
        self.name = name; self.chip = chip; self.diagonal = diagonal; self.ppi = ppi
        self.hasLiDAR = lidar; self.hasProMotion = proMotion
    }
}

public enum DeviceCatalog {
    /// The model identifier. In the simulator this is the simulated device's identifier.
    public static var identifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    public static var isSimulator: Bool {
        ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] != nil
    }

    public static var current: DeviceModelInfo? { info(for: identifier) }

    public static func info(for identifier: String) -> DeviceModelInfo? { table[identifier] }

    /// "iPhone 17 Pro Max" or, for unknown models, "iPhone (iPhone19,1)".
    public static func displayName(for identifier: String) -> String {
        if let known = table[identifier] { return known.name }
        let family = identifier.prefix { $0.isLetter }
        return family.isEmpty ? identifier : "\(family) (\(identifier))"
    }

    static let table: [String: DeviceModelInfo] = {
        var t: [String: DeviceModelInfo] = [:]
        func add(_ ids: [String], _ info: DeviceModelInfo) { for id in ids { t[id] = info } }
        // iPhone 17 family (2025)
        add(["iPhone18,1"], .init("iPhone 17 Pro", "A19 Pro", 6.3, 460, lidar: true, proMotion: true))
        add(["iPhone18,2"], .init("iPhone 17 Pro Max", "A19 Pro", 6.9, 460, lidar: true, proMotion: true))
        add(["iPhone18,3"], .init("iPhone 17", "A19", 6.3, 460, proMotion: true))
        add(["iPhone18,4"], .init("iPhone Air", "A19 Pro", 6.5, 460, proMotion: true))
        // iPhone 16 family
        add(["iPhone17,1"], .init("iPhone 16 Pro", "A18 Pro", 6.3, 460, lidar: true, proMotion: true))
        add(["iPhone17,2"], .init("iPhone 16 Pro Max", "A18 Pro", 6.9, 460, lidar: true, proMotion: true))
        add(["iPhone17,3"], .init("iPhone 16", "A18", 6.1, 460))
        add(["iPhone17,4"], .init("iPhone 16 Plus", "A18", 6.7, 460))
        add(["iPhone17,5"], .init("iPhone 16e", "A18", 6.1, 460))
        // iPhone 15 family
        add(["iPhone16,1"], .init("iPhone 15 Pro", "A17 Pro", 6.1, 460, lidar: true, proMotion: true))
        add(["iPhone16,2"], .init("iPhone 15 Pro Max", "A17 Pro", 6.7, 460, lidar: true, proMotion: true))
        add(["iPhone15,4"], .init("iPhone 15", "A16 Bionic", 6.1, 460))
        add(["iPhone15,5"], .init("iPhone 15 Plus", "A16 Bionic", 6.7, 460))
        // iPhone 14 family
        add(["iPhone15,2"], .init("iPhone 14 Pro", "A16 Bionic", 6.1, 460, lidar: true, proMotion: true))
        add(["iPhone15,3"], .init("iPhone 14 Pro Max", "A16 Bionic", 6.7, 460, lidar: true, proMotion: true))
        add(["iPhone14,7"], .init("iPhone 14", "A15 Bionic", 6.1, 460))
        add(["iPhone14,8"], .init("iPhone 14 Plus", "A15 Bionic", 6.7, 458))
        // iPhone 13 family and SE
        add(["iPhone14,2"], .init("iPhone 13 Pro", "A15 Bionic", 6.1, 460, lidar: true, proMotion: true))
        add(["iPhone14,3"], .init("iPhone 13 Pro Max", "A15 Bionic", 6.7, 458, lidar: true, proMotion: true))
        add(["iPhone14,4"], .init("iPhone 13 mini", "A15 Bionic", 5.4, 476))
        add(["iPhone14,5"], .init("iPhone 13", "A15 Bionic", 6.1, 460))
        add(["iPhone14,6"], .init("iPhone SE (3rd generation)", "A15 Bionic", 4.7, 326))
        // iPhone 12 family
        add(["iPhone13,1"], .init("iPhone 12 mini", "A14 Bionic", 5.4, 476))
        add(["iPhone13,2"], .init("iPhone 12", "A14 Bionic", 6.1, 460))
        add(["iPhone13,3"], .init("iPhone 12 Pro", "A14 Bionic", 6.1, 460, lidar: true))
        add(["iPhone13,4"], .init("iPhone 12 Pro Max", "A14 Bionic", 6.7, 458, lidar: true))
        // iPad Pro
        add(["iPad17,1", "iPad17,2"], .init("iPad Pro 11-inch (M5)", "M5", 11.1, 264, lidar: true, proMotion: true))
        add(["iPad17,3", "iPad17,4"], .init("iPad Pro 13-inch (M5)", "M5", 13.0, 264, lidar: true, proMotion: true))
        add(["iPad16,3", "iPad16,4"], .init("iPad Pro 11-inch (M4)", "M4", 11.1, 264, lidar: true, proMotion: true))
        add(["iPad16,5", "iPad16,6"], .init("iPad Pro 13-inch (M4)", "M4", 13.0, 264, lidar: true, proMotion: true))
        add(["iPad14,3", "iPad14,4"], .init("iPad Pro 11-inch (4th generation)", "M2", 11.0, 264, lidar: true, proMotion: true))
        add(["iPad14,5", "iPad14,6"], .init("iPad Pro 12.9-inch (6th generation)", "M2", 12.9, 264, lidar: true, proMotion: true))
        // iPad Air, mini, iPad
        add(["iPad15,3", "iPad15,4"], .init("iPad Air 11-inch (M3)", "M3", 10.9, 264))
        add(["iPad15,5", "iPad15,6"], .init("iPad Air 13-inch (M3)", "M3", 12.9, 264))
        add(["iPad14,8", "iPad14,9"], .init("iPad Air 11-inch (M2)", "M2", 10.9, 264))
        add(["iPad14,10", "iPad14,11"], .init("iPad Air 13-inch (M2)", "M2", 12.9, 264))
        add(["iPad16,1", "iPad16,2"], .init("iPad mini (A17 Pro)", "A17 Pro", 8.3, 326))
        add(["iPad15,7", "iPad15,8"], .init("iPad (A16)", "A16", 10.9, 264))
        return t
    }()
}
