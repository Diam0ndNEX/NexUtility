import Foundation

/// The seven tool groups. Each one is owned by one feature package (see docs/ARCHITECTURE.md).
/// The raw value is stored in favorites, history and deep links, so never rename a case.
public enum ToolCategory: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case documents
    case archives
    case media
    case network
    case developer
    case everyday
    case device

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .documents: "Documents"
        case .archives: "Archives & Files"
        case .media: "Media"
        case .network: "Network"
        case .developer: "Developer & Text"
        case .everyday: "Everyday"
        case .device: "Device & Diagnostics"
        }
    }

    public var shortTitle: String {
        switch self {
        case .archives: "Archives"
        case .developer: "Developer"
        case .device: "Device"
        default: title
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .documents: "doc.richtext"
        case .archives: "archivebox"
        case .media: "photo.on.rectangle.angled"
        case .network: "network"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .everyday: "square.grid.2x2"
        case .device: "iphone.gen3.radiowaves.left.and.right"
        }
    }

    public var summary: String {
        switch self {
        case .documents: "PDF tools, OCR, batch rename, checksums"
        case .archives: "File manager, extract and create zip, rar, 7z, tar and more"
        case .media: "Convert and compress images, video, audio, GIFs, redact"
        case .network: "Ping, DNS, ports, LAN scan, speed and health tests"
        case .developer: "JSON, regex, encoders, diff, QR and text tools"
        case .everyday: "Calculators, clipboard history, sound meter, ruler"
        case .device: "Live monitor, hardware tests, system info, reports"
        }
    }

    /// The package that owns this group.
    public var packageName: String {
        switch self {
        case .documents: "NexDocs"
        case .archives: "NexArchive"
        case .media: "NexMedia"
        case .network: "NexNet"
        case .developer: "NexDev"
        case .everyday: "NexEveryday"
        case .device: "NexDevice"
        }
    }
}
