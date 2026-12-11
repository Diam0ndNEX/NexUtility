import Foundation

/// A saved code in the library: what it says and how it looks.
public struct QRDocument: Codable, Hashable, Sendable {
    public var name: String
    public var content: QRContent
    public var style: CodeStyle
    public var createdAt: Date

    public init(name: String, content: QRContent, style: CodeStyle, createdAt: Date = Date()) {
        self.name = name; self.content = content; self.style = style; self.createdAt = createdAt
    }

    /// What goes into the code. Linear barcodes hold the plain text only.
    public var payload: String { style.symbology.isLinear ? content.text.trimmingCharacters(in: .whitespacesAndNewlines) : content.payload }

    public func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return [name, content.summary, content.type.title, style.symbology.title, payload].contains { $0.lowercased().contains(q) }
    }
}

/// Ready-made starting points: content type, caption and look.
public struct QRTemplate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let apply: @Sendable (inout QRContent, inout CodeStyle) -> Void

    public static let all: [QRTemplate] = [
        QRTemplate(id: "wifi-card", title: "Guest Wi-Fi card", symbol: "wifi") { c, s in
            c.type = .wifi
            s.caption = "Scan to join the Wi-Fi"
            s.moduleShape = .rounded; s.eyeFrame = .rounded; s.eyeBall = .rounded
            s.foreground = "#111827"; s.background = "#FFFFFF"; s.cornerRadius = 8
        },
        QRTemplate(id: "menu", title: "Restaurant menu", symbol: "fork.knife") { c, s in
            c.type = .url
            s.caption = "Menu"
            s.moduleShape = .dots; s.eyeFrame = .circle; s.eyeBall = .circle
            s.foreground = "#7C2D12"; s.background = "#FFF7ED"
        },
        QRTemplate(id: "review", title: "Leave a review", symbol: "star.bubble") { c, s in
            c.type = .url
            s.caption = "Enjoyed your visit? Leave us a review"
            s.moduleShape = .rounded; s.eyeFrame = .leaf; s.eyeBall = .leaf
            s.fill = .linear; s.foreground = "#B45309"; s.foreground2 = "#DC2626"
        },
        QRTemplate(id: "business-card", title: "Business card", symbol: "person.crop.rectangle") { c, s in
            c.type = .contact
            s.caption = ""
            s.moduleShape = .square; s.eyeFrame = .rounded; s.eyeBall = .square
            s.foreground = "#0F172A"; s.correction = .Q
        },
        QRTemplate(id: "event", title: "Event invite", symbol: "calendar.badge.plus") { c, s in
            c.type = .event
            s.caption = "Add to calendar"
            s.moduleShape = .connected; s.eyeFrame = .rounded; s.eyeBall = .circle
            s.fill = .linear; s.foreground = "#7C3AED"; s.foreground2 = "#2563EB"
        },
        QRTemplate(id: "social", title: "Follow me", symbol: "person.2") { c, s in
            c.type = .social
            s.caption = "Follow me"
            s.moduleShape = .dots; s.eyeFrame = .circle; s.eyeBall = .circle
            s.fill = .radial; s.foreground = "#DB2777"; s.foreground2 = "#F59E0B"
        },
        QRTemplate(id: "location", title: "Find us", symbol: "mappin.and.ellipse") { c, s in
            c.type = .location
            s.caption = "Directions"
            s.moduleShape = .rounded; s.eyeFrame = .rounded; s.eyeBall = .rounded
            s.foreground = "#065F46"
        },
        QRTemplate(id: "plain", title: "Plain black and white", symbol: "qrcode") { _, s in
            let symbology = s.symbology
            s = CodeStyle()
            s.symbology = symbology
        },
    ]
}
