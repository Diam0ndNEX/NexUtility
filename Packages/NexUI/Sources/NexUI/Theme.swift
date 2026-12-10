import SwiftUI
import NexCore

public extension Color {
    /// "#RRGGBB" or "RRGGBB".
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: 1)
    }
}

public extension AppearanceMode {
    /// nil = follow the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

public extension AccentPreset {
    var color: Color { Color(hex: hex) }
}

public extension ToolCategory {
    /// Each group has its own colour so cards and icons are easy to tell apart.
    var tint: Color {
        switch self {
        case .documents: Color(hex: "#F97316")
        case .archives: Color(hex: "#EAB308")
        case .media: Color(hex: "#EC4899")
        case .network: Color(hex: "#22D3EE")
        case .developer: Color(hex: "#8B5CF6")
        case .everyday: Color(hex: "#22C55E")
        case .device: Color(hex: "#3B82F6")
        }
    }
}

/// Rounded square tool icon used in lists, cards and the widget.
public struct ToolIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 34

    public init(symbol: String, tint: Color, size: CGFloat = 34) {
        self.symbol = symbol; self.tint = tint; self.size = size
    }

    public init(_ info: ToolInfo, size: CGFloat = 34) {
        self.init(symbol: info.symbol, tint: info.category.tint, size: size)
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityHidden(true)
    }
}

/// A list row for a tool.
public struct ToolRow: View {
    let info: ToolInfo
    public init(_ info: ToolInfo) { self.info = info }
    public var body: some View {
        HStack(spacing: 12) {
            ToolIcon(info)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title).font(.body.weight(.medium))
                Text(info.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// A grid card for a tool (Home favorites).
public struct ToolCard: View {
    let info: ToolInfo
    public init(_ info: ToolInfo) { self.info = info }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ToolIcon(info, size: 38)
            Text(info.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(12)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
