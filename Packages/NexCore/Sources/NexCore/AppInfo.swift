import Foundation

public enum AppInfo {
    public static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    public static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    public static var versionLine: String { "\(version) (\(build))" }
    /// Deep link scheme: nexutility://tool/<id>, nexutility://category/<id>, nexutility://tab/<id>
    public static let urlScheme = "nexutility"
}

/// Parsed nexutility:// links (widgets, Shortcuts, the share extension).
public enum DeepLink: Equatable, Sendable {
    case tool(String)
    case category(ToolCategory)
    case tab(String)
    case inbox

    public init?(url: URL) {
        guard url.scheme?.lowercased() == AppInfo.urlScheme else { return nil }
        let host = url.host?.lowercased() ?? ""
        let value = url.pathComponents.dropFirst().first ?? ""
        switch host {
        case "tool" where !value.isEmpty: self = .tool(value)
        case "category":
            guard let c = ToolCategory(rawValue: value) else { return nil }
            self = .category(c)
        case "tab" where !value.isEmpty: self = .tab(value)
        case "inbox": self = .inbox
        default: return nil
        }
    }

    public var url: URL {
        switch self {
        case .tool(let id): URL(string: "\(AppInfo.urlScheme)://tool/\(id)")!
        case .category(let c): URL(string: "\(AppInfo.urlScheme)://category/\(c.rawValue)")!
        case .tab(let t): URL(string: "\(AppInfo.urlScheme)://tab/\(t)")!
        case .inbox: URL(string: "\(AppInfo.urlScheme)://inbox")!
        }
    }
}
