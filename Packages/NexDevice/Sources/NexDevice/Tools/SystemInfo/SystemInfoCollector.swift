import Foundation
import UIKit
import Metal
import LocalAuthentication
import ARKit
import CoreNFC
import NexCore

/// A titled list of label/value pairs. Used by System Info, the checkup report and Copy as Text.
public struct InfoSection: Identifiable, Equatable, Sendable {
    public var title: String
    public var rows: [InfoRow]
    public var id: String { title }
    public init(_ title: String, _ rows: [InfoRow]) { self.title = title; self.rows = rows }
}

public struct InfoRow: Identifiable, Equatable, Sendable {
    public var label: String
    public var value: String
    public var id: String { label }
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
}

public enum InfoText {
    /// Plain text: "== Title ==" then "Label: value" lines.
    public static func render(_ sections: [InfoSection]) -> String {
        sections.map { s in
            (["== \(s.title) =="] + s.rows.map { "\($0.label): \($0.value)" }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// Current screen facts. iOS 27 has no UIScreen.main for scene apps, so it reads the first window scene.
@MainActor
enum ScreenInfo {
    static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    static var maxFPS: Int { screen?.maximumFramesPerSecond ?? 60 }
}

@MainActor
public enum SystemInfoCollector {
    public static func collect(now: Date = Date()) -> [InfoSection] {
        [device(), screen(), gpu(), software(now: now), capabilities()]
    }

    static func device() -> InfoSection {
        let id = DeviceCatalog.identifier
        let model = DeviceCatalog.current
        var rows = [InfoRow("Model", DeviceCatalog.displayName(for: id)), InfoRow("Identifier", id)]
        if DeviceCatalog.isSimulator { rows.append(InfoRow("Running in", "Simulator")) }
        if let chip = model?.chip { rows.append(InfoRow("Chip", chip)) }
        let cores = ProcessInfo.processInfo.processorCount
        if let p = Sysctl.int("hw.perflevel0.physicalcpu"), let e = Sysctl.int("hw.perflevel1.physicalcpu") {
            rows.append(InfoRow("CPU cores", "\(cores) (\(p) performance, \(e) efficiency)"))
        } else {
            rows.append(InfoRow("CPU cores", "\(cores)"))
        }
        let ram = ProcessInfo.processInfo.physicalMemory
        rows.append(InfoRow("Memory", "\(MemoryStats.marketingGB(ram)) GB"))
        if let s = StorageStats.snapshot() {
            rows.append(InfoRow("Storage", "\(s.marketingSize) (\(ByteCount.string(s.availableImportant)) free)"))
        }
        let idiom: String = switch UIDevice.current.userInterfaceIdiom {
        case .phone: "iPhone"
        case .pad: "iPad"
        default: "Other"
        }
        rows.append(InfoRow("Interface", idiom))
        return InfoSection("Device", rows)
    }

    static func screen() -> InfoSection {
        var rows: [InfoRow] = []
        guard let screen = ScreenInfo.screen else { return InfoSection("Screen", [InfoRow("Screen", "Not available")]) }
        let px = screen.nativeBounds.size
        let pt = screen.bounds.size
        let w = Int(min(px.width, px.height)), h = Int(max(px.width, px.height))
        rows.append(InfoRow("Resolution", "\(w) × \(h) pixels"))
        rows.append(InfoRow("Size in points", "\(Int(min(pt.width, pt.height))) × \(Int(max(pt.width, pt.height))) @\(Int(screen.nativeScale))x"))
        if let m = DeviceCatalog.current {
            rows.append(InfoRow("Diagonal", String(format: "%.1f in (%.1f cm)", m.diagonal, m.diagonal * 2.54)))
            rows.append(InfoRow("Pixel density", "\(m.ppi) ppi"))
        } else {
            rows.append(InfoRow("Pixel density", "Unknown for this model"))
        }
        rows.append(InfoRow("Max refresh rate", "\(screen.maximumFramesPerSecond) Hz"))
        let potential = screen.potentialEDRHeadroom
        rows.append(InfoRow("HDR (EDR)", potential > 1.01 ? String(format: "Yes, up to %.1f× SDR white", potential) : "No"))
        rows.append(InfoRow("Brightness", percentText(Double(screen.brightness))))
        return InfoSection("Screen", rows)
    }

    static func gpu() -> InfoSection {
        guard let device = MTLCreateSystemDefaultDevice() else { return InfoSection("Graphics", [InfoRow("Metal", "Not available")]) }
        var rows = [InfoRow("GPU", device.name)]
        // Raw values so newer families (Apple 10 = A19/M5) work without depending on the SDK naming them.
        for raw in stride(from: 1012, through: 1006, by: -1) {
            if let family = MTLGPUFamily(rawValue: raw), device.supportsFamily(family) {
                rows.append(InfoRow("GPU family", "Apple \(raw - 1000)"))
                break
            }
        }
        if let m4 = MTLGPUFamily(rawValue: 5002), device.supportsFamily(m4) { rows.append(InfoRow("Metal", "Metal 4")) }
        else if device.supportsFamily(.metal3) { rows.append(InfoRow("Metal", "Metal 3")) }
        rows.append(InfoRow("Ray tracing", device.supportsRaytracing ? "Yes" : "No"))
        rows.append(InfoRow("Unified memory", device.hasUnifiedMemory ? "Yes" : "No"))
        rows.append(InfoRow("GPU working set", ByteCount.string(Int64(device.recommendedMaxWorkingSetSize))))
        rows.append(InfoRow("Threadgroup memory", ByteCount.string(Int64(device.maxThreadgroupMemoryLength))))
        rows.append(InfoRow("GPU cores", "Not reported by iOS"))
        return InfoSection("Graphics", rows)
    }

    static func software(now: Date) -> InfoSection {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var version = "\(v.majorVersion).\(v.minorVersion)"
        if v.patchVersion > 0 { version += ".\(v.patchVersion)" }
        var rows = [InfoRow(UIDevice.current.systemName, version)]
        if let build = Sysctl.string("kern.osversion") { rows.append(InfoRow("Build", build)) }
        if let kernel = Sysctl.string("kern.osrelease") { rows.append(InfoRow("Darwin kernel", kernel)) }
        rows.append(InfoRow("Uptime", DurationText.long(Sysctl.uptime(now: now))))
        if let boot = Sysctl.bootTime { rows.append(InfoRow("Last restart", boot.formatted(date: .abbreviated, time: .shortened))) }
        rows.append(InfoRow("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off"))
        rows.append(InfoRow("Thermal state", ProcessInfo.processInfo.thermalState.title))
        rows.append(InfoRow("NexUtility", AppInfo.versionLine))
        return InfoSection("Software", rows)
    }

    static func capabilities() -> InfoSection {
        var rows: [InfoRow] = []
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let bio: String = switch ctx.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: "None or not enrolled"
        }
        rows.append(InfoRow("Biometrics", bio))
        rows.append(InfoRow("LiDAR", ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) ? "Yes" : "No"))
        rows.append(InfoRow("NFC reading", NFCNDEFReaderSession.readingAvailable ? "Available" : "Not available to this app"))
        rows.append(InfoRow("Multitasking", UIDevice.current.isMultitaskingSupported ? "Yes" : "No"))
        return InfoSection("Capabilities", rows)
    }
}
