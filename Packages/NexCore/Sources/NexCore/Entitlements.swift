import Foundation
#if canImport(Security) && os(iOS)
import Security

@_silgen_name("SecTaskCreateFromSelf")
private func _SecTaskCreateFromSelf(_ allocator: CFAllocator?) -> CFTypeRef?

@_silgen_name("SecTaskCopyValueForEntitlement")
private func _SecTaskCopyValueForEntitlement(_ task: CFTypeRef, _ entitlement: CFString,
                                             _ error: UnsafeMutablePointer<Unmanaged<CFError>?>?) -> CFTypeRef?
#endif

/// Reads the entitlements this process was really signed with (after Flarestore re-signs the app).
public enum Entitlements {
    public static func value(_ key: String) -> Any? {
        #if canImport(Security) && os(iOS)
        guard let task = _SecTaskCreateFromSelf(nil) else { return nil }
        return _SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        #else
        return nil
        #endif
    }

    public static func strings(_ key: String) -> [String] {
        switch value(key) {
        case let a as [String]: a
        case let s as String: [s]
        default: []
        }
    }

    public static func bool(_ key: String) -> Bool { (value(key) as? Bool) ?? false }

    /// The keys the capability check reports.
    public static let watched: [String] = [
        "application-identifier",
        "com.apple.developer.team-identifier",
        "get-task-allow",
        "com.apple.security.application-groups",
        "com.apple.developer.icloud-container-identifiers",
        "com.apple.developer.ubiquity-container-identifiers",
        "com.apple.developer.icloud-services",
        "com.apple.developer.ubiquity-kvstore-identifier",
        "com.apple.developer.networking.wifi-info",
        "com.apple.developer.networking.multicast",
        "com.apple.developer.nfc.readersession.formats",
        "com.apple.developer.kernel.increased-memory-limit",
        "com.apple.developer.kernel.extended-virtual-addressing",
        "com.apple.developer.networking.networkextension",
        "keychain-access-groups",
    ]

    /// Finds the App Group to use: the signed entitlement first (signers may rename it), else Info.plist `NexAppGroup`.
    public static func discoverAppGroup(bundle: Bundle = .main) -> String? {
        if let first = strings("com.apple.security.application-groups").first { return first }
        return bundle.object(forInfoDictionaryKey: "NexAppGroup") as? String
    }
}

/// The signing profile embedded by the signer (embedded.mobileprovision).
public struct ProvisioningProfile: Sendable {
    public let name: String
    public let teamName: String
    public let teamID: String
    public let appIDName: String
    public let expiration: Date?
    public let isDevelopment: Bool
    public let deviceCount: Int
    public let entitlementKeys: [String]
    public let entitlementsDescription: [String: String]

    public static func load(from bundleURL: URL = Bundle.main.bundleURL) -> ProvisioningProfile? {
        let url = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    /// The profile is CMS-signed; the plist sits in it as plain text.
    public static func parse(_ data: Data) -> ProvisioningProfile? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else { return nil }
        let ents = plist["Entitlements"] as? [String: Any] ?? [:]
        var described: [String: String] = [:]
        for (k, v) in ents { described[k] = describe(v) }
        return ProvisioningProfile(
            name: plist["Name"] as? String ?? "?",
            teamName: plist["TeamName"] as? String ?? "?",
            teamID: (plist["TeamIdentifier"] as? [String])?.first ?? "?",
            appIDName: plist["AppIDName"] as? String ?? "?",
            expiration: plist["ExpirationDate"] as? Date,
            isDevelopment: (ents["get-task-allow"] as? Bool) ?? false,
            deviceCount: (plist["ProvisionedDevices"] as? [Any])?.count ?? 0,
            entitlementKeys: ents.keys.sorted(),
            entitlementsDescription: described
        )
    }

    public static func describeAny(_ v: Any) -> String { describe(v) }

    static func describe(_ v: Any) -> String {
        switch v {
        case let a as [Any]: return "[" + a.map(describe).joined(separator: ", ") + "]"
        case let b as Bool: return b ? "true" : "false"
        default: return "\(v)"
        }
    }
}
